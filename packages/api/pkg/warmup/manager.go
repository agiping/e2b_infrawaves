package warmup

import (
	"context"
	"fmt"
	"strings"
	"sync"
	"time"

	"go.uber.org/zap"

	"github.com/e2b-dev/infra/packages/db/queries"
	"github.com/e2b-dev/infra/packages/shared/pkg/logger"
)

type SandboxCreator interface {
	CreateSandbox(
		ctx context.Context,
		sandboxID, executionID, alias string,
		teamID string,
		build queries.EnvBuild,
		metadata map[string]string,
		envVars map[string]string,
		startTime, endTime time.Time,
		timeout time.Duration,
		isResume bool,
		nodeID *string,
		baseTemplateID string,
		autoPause bool,
		envdAuthToken *string,
		allowInternetAccess *bool,
	) (interface{}, error)
}

type TemplateBuildInfoGetter interface {
	GetTemplateBuild(ctx context.Context, templateID string, teamID string) (queries.EnvBuild, error)
	GetLatestTemplateBuilds(ctx context.Context, templateID string, limit int) ([]queries.EnvBuild, error)
}

type SandboxTTLUpdater interface {
	UpdateSandboxTTL(ctx context.Context, sandboxID string, endTime time.Time) error
}

type SandboxDeleter interface {
	DeleteSandbox(ctx context.Context, sandboxID string) error
}

type Manager struct {
	mu sync.RWMutex

	config Config
	store  *Store

	sandboxCreator  SandboxCreator
	buildInfoGetter TemplateBuildInfoGetter
	ttlUpdater      SandboxTTLUpdater
	sandboxDeleter  SandboxDeleter
	teamID          string

	keepAliveManager *KeepAliveManager
	replenishManager *ReplenishManager

	ctx    context.Context
	cancel context.CancelFunc
}

func NewManager(
	config Config,
	store *Store,
	sandboxCreator SandboxCreator,
	buildInfoGetter TemplateBuildInfoGetter,
	ttlUpdater SandboxTTLUpdater,
	sandboxDeleter SandboxDeleter,
	teamID string,
) *Manager {
	ctx, cancel := context.WithCancel(context.Background())

	m := &Manager{
		config:          config,
		store:           store,
		sandboxCreator:  sandboxCreator,
		buildInfoGetter: buildInfoGetter,
		ttlUpdater:      ttlUpdater,
		sandboxDeleter:  sandboxDeleter,
		teamID:          teamID,
		ctx:             ctx,
		cancel:          cancel,
	}

	m.keepAliveManager = NewKeepAliveManager(m, store, config.RefreshInterval)
	m.replenishManager = NewReplenishManager(m, store, config.ReplenishInterval)

	return m
}

// Start starts the manager
func (m *Manager) Start(ctx context.Context) {
	templateIDs := make([]string, 0, len(m.config.Templates))
	for _, cfg := range m.config.Templates {
		templateIDs = append(templateIDs, cfg.TemplateID)
	}
	if err := m.store.ClearAllPools(ctx, templateIDs); err != nil {
		zap.L().Warn("failed to clear pools on startup", zap.Error(err))
	} else {
		zap.L().Info("cleared all warmup pools on startup", zap.Int("templates", len(templateIDs)))
	}

	m.populateAll(ctx)

	go m.keepAliveManager.Start(m.ctx)
	go m.replenishManager.Start(m.ctx)
}

// Stop stops the manager
func (m *Manager) Stop() {
	m.cancel()

	ctx := context.Background()
	m.mu.RLock()
	templateIDs := make([]string, 0, len(m.config.Templates))
	for _, cfg := range m.config.Templates {
		templateIDs = append(templateIDs, cfg.TemplateID)
	}
	m.mu.RUnlock()

	if len(templateIDs) > 0 {
		if err := m.store.ClearAllPools(ctx, templateIDs); err != nil {
			zap.L().Warn("failed to clear pools on shutdown", zap.Error(err))
		} else {
			zap.L().Info("cleared all warmup pools on shutdown", zap.Int("templates", len(templateIDs)))
		}
	}
}

// AcquireSandbox acquires a sandbox from the warmup pool
func (m *Manager) AcquireSandbox(
	ctx context.Context,
	templateID string,
	timeout time.Duration,
) (sandboxID string, err error) {
	sandboxID, _, err = m.store.PopFromPool(ctx, templateID)
	if err != nil {
		if err == ErrPoolEmpty {
			zap.L().Info("warmup pool is empty, falling back to direct sandbox creation",
				zap.String("template_id", templateID),
			)
			return m.createSandboxOnDemand(ctx, templateID, timeout)
		}
		return "", fmt.Errorf("failed to pop from pool: %w", err)
	}

	newEndTime := time.Now().Add(timeout)
	if err := m.ttlUpdater.UpdateSandboxTTL(ctx, sandboxID, newEndTime); err != nil {
		zap.L().Warn("failed to update sandbox TTL",
			logger.WithSandboxID(sandboxID),
			zap.Error(err),
		)
		m.store.AddToPool(ctx, templateID, sandboxID, newEndTime)
		return "", fmt.Errorf("failed to update sandbox TTL: %w", err)
	}

	go m.replenishPool(context.Background(), templateID)

	return sandboxID, nil
}

// createSandboxOnDemand creates a sandbox directly when pool is empty
func (m *Manager) createSandboxOnDemand(ctx context.Context, templateID string, timeout time.Duration) (string, error) {
	build, err := m.buildInfoGetter.GetTemplateBuild(ctx, templateID, m.teamID)
	if err != nil {
		return "", fmt.Errorf("failed to get template build: %w", err)
	}

	sandboxID := fmt.Sprintf("warmup-%s", generateShortID())
	executionID := generateShortID()
	startTime := time.Now()
	endTime := startTime.Add(timeout)

	sandboxResp, err := m.sandboxCreator.CreateSandbox(
		ctx,
		sandboxID,
		executionID,
		templateID,
		m.teamID,
		build,
		map[string]string{"warmup": "true", "on_demand": "true"},
		map[string]string{},
		startTime,
		endTime,
		timeout,
		false,
		nil,
		templateID,
		false,
		nil,
		nil,
	)
	if err != nil {
		return "", fmt.Errorf("failed to create sandbox: %w", err)
	}

	actualSandboxID := sandboxID
	if respMap, ok := sandboxResp.(map[string]interface{}); ok {
		if id, exists := respMap["sandboxID"]; exists {
			if idStr, ok := id.(string); ok && idStr != "" {
				actualSandboxID = idStr
			}
		}
		if id, exists := respMap["sandbox_id"]; exists {
			if idStr, ok := id.(string); ok && idStr != "" {
				actualSandboxID = idStr
			}
		}
	}

	zap.L().Info("created sandbox on demand",
		logger.WithSandboxID(actualSandboxID),
		zap.String("template_id", templateID),
		zap.Duration("timeout", timeout),
	)

	return actualSandboxID, nil
}

// AcquireSandboxes acquires multiple sandboxes from the warmup pool
func (m *Manager) AcquireSandboxes(
	ctx context.Context,
	templateID string,
	count int,
	timeout time.Duration,
) ([]string, error) {
	if count <= 0 {
		return nil, fmt.Errorf("count must be greater than 0")
	}

	sandboxIDs := make([]string, 0, count)
	acquiredFromPool := 0

	for i := 0; i < count; i++ {
		sandboxID, _, err := m.store.PopFromPool(ctx, templateID)
		if err != nil {
			if err == ErrPoolEmpty {
				break
			}
			zap.L().Warn("failed to pop from pool, continuing",
				zap.String("template_id", templateID),
				zap.Int("acquired", len(sandboxIDs)),
				zap.Error(err),
			)
			break
		}

		newEndTime := time.Now().Add(timeout)
		if err := m.ttlUpdater.UpdateSandboxTTL(ctx, sandboxID, newEndTime); err != nil {
			zap.L().Warn("failed to update sandbox TTL, returning to pool",
				logger.WithSandboxID(sandboxID),
				zap.Error(err),
			)
			m.store.AddToPool(ctx, templateID, sandboxID, newEndTime)
			continue
		}

		sandboxIDs = append(sandboxIDs, sandboxID)
		acquiredFromPool++
	}

	if acquiredFromPool > 0 {
		go m.replenishPool(context.Background(), templateID)
	}

	remaining := count - len(sandboxIDs)
	if remaining > 0 {
		zap.L().Info("creating remaining sandboxes on demand",
			zap.String("template_id", templateID),
			zap.Int("from_pool", acquiredFromPool),
			zap.Int("on_demand", remaining),
		)

		for i := 0; i < remaining; i++ {
			sandboxID, err := m.createSandboxOnDemand(ctx, templateID, timeout)
			if err != nil {
				zap.L().Error("failed to create sandbox on demand",
					zap.String("template_id", templateID),
					zap.Int("attempt", i+1),
					zap.Int("remaining", remaining),
					zap.Error(err),
				)
				continue
			}
			sandboxIDs = append(sandboxIDs, sandboxID)
		}
	}

	if len(sandboxIDs) == 0 {
		return nil, fmt.Errorf("failed to acquire any sandboxes")
	}

	zap.L().Info("acquired sandboxes",
		zap.String("template_id", templateID),
		zap.Int("requested", count),
		zap.Int("acquired", len(sandboxIDs)),
		zap.Int("from_pool", acquiredFromPool),
		zap.Int("on_demand", len(sandboxIDs)-acquiredFromPool),
	)

	return sandboxIDs, nil
}

// GetPoolStatus gets the pool status
func (m *Manager) GetPoolStatus(ctx context.Context, templateID string) (*PoolStatus, error) {
	size, err := m.store.GetPoolSize(ctx, templateID)
	if err != nil {
		return nil, err
	}

	var targetSize int
	for _, cfg := range m.config.Templates {
		if cfg.TemplateID == templateID {
			targetSize = cfg.PoolSize
			break
		}
	}
	if targetSize == 0 {
		targetSize = m.config.DefaultPoolSize
	}

	return &PoolStatus{
		TemplateID: templateID,
		PoolSize:   targetSize,
		Available:  size,
		InUse:      0,
	}, nil
}

// GetPoolSandboxes gets all sandbox details from the pool
func (m *Manager) GetPoolSandboxes(ctx context.Context, templateID string) ([]SandboxInfo, error) {
	return m.store.GetAllSandboxInfos(ctx, templateID)
}

// MarkSandboxReady marks a sandbox as ready
func (m *Manager) MarkSandboxReady(ctx context.Context, sandboxID string) error {
	return m.store.MarkSandboxReady(ctx, sandboxID)
}

// GetSandboxReadyStatus gets the ready status of a sandbox
func (m *Manager) GetSandboxReadyStatus(ctx context.Context, sandboxID string) (bool, error) {
	return m.store.GetSandboxReadyStatus(ctx, sandboxID)
}

// populateAll warms up all configured templates
func (m *Manager) populateAll(ctx context.Context) {
	for _, cfg := range m.config.Templates {
		go m.populateTemplate(ctx, cfg)
	}
}

// populateTemplate warms up sandboxes for a specific template
func (m *Manager) populateTemplate(ctx context.Context, cfg TemplateWarmupConfig) {
	m.warmupTemplate(ctx, cfg.TemplateID, cfg.PoolSize)
}

// warmupTemplate warms up a template
func (m *Manager) warmupTemplate(ctx context.Context, templateID string, count int) {
	created := 0
	for i := 0; i < count; i++ {
		select {
		case <-ctx.Done():
			return
		default:
		}

		var locked bool
		var err error
		for retry := 0; retry < 3; retry++ {
			locked, err = m.store.TryLock(ctx, templateID, m.config.LockTimeout)
			if err == nil && locked {
				break
			}
			if retry < 2 {
				time.Sleep(100 * time.Millisecond)
			}
		}

		if err != nil {
			zap.L().Error("failed to acquire lock for warmup",
				zap.String("template_id", templateID),
				zap.Error(err),
			)
			continue
		}

		if !locked {
			zap.L().Debug("lock not acquired, skipping",
				zap.String("template_id", templateID),
			)
			continue
		}

		currentSize, err := m.store.GetPoolSize(ctx, templateID)
		if err == nil && currentSize >= count {
			m.store.ReleaseLock(ctx, templateID)
			zap.L().Info("pool already at target size",
				zap.String("template_id", templateID),
				zap.Int("current_size", currentSize),
				zap.Int("target_size", count),
			)
			return
		}

		sandbox, err := m.createWarmupSandbox(ctx, templateID)
		if err != nil {
			errMsg := err.Error()
			// Check if template not found - if so, remove config and stop warmup
			if strings.Contains(errMsg, "template not found") ||
				strings.Contains(errMsg, "not found") ||
				strings.Contains(errMsg, "404") {
				zap.L().Warn("template not found during warmup, removing config",
					zap.String("template_id", templateID),
					zap.Error(err),
				)
				m.store.ReleaseLock(ctx, templateID)
				// Remove the template config to stop future warmup attempts
				_ = m.RemoveTemplateConfig(templateID)
				return
			}

			zap.L().Error("failed to create warmup sandbox",
				zap.String("template_id", templateID),
				zap.Int("attempt", i+1),
				zap.Int("total_needed", count),
				zap.Error(err),
			)
			m.store.ReleaseLock(ctx, templateID)
			continue
		}

		if err := m.store.AddToPool(ctx, templateID, sandbox.SandboxID, sandbox.EndTime); err != nil {
			zap.L().Error("failed to add sandbox to pool",
				logger.WithSandboxID(sandbox.SandboxID),
				zap.Error(err),
			)
			m.store.ReleaseLock(ctx, templateID)
			continue
		}

		created++
		zap.L().Info("warmup sandbox created and added to pool",
			zap.String("template_id", templateID),
			logger.WithSandboxID(sandbox.SandboxID),
			zap.Int("created", created),
			zap.Int("target", count),
		)

		m.store.ReleaseLock(ctx, templateID)
	}

	if created < count {
		zap.L().Warn("warmup completed with fewer sandboxes than requested",
			zap.String("template_id", templateID),
			zap.Int("created", created),
			zap.Int("requested", count),
		)
	} else {
		zap.L().Info("warmup completed successfully",
			zap.String("template_id", templateID),
			zap.Int("created", created),
		)
	}
}

// createWarmupSandbox creates a warmup sandbox
func (m *Manager) createWarmupSandbox(ctx context.Context, templateID string) (*WarmupSandbox, error) {
	build, err := m.buildInfoGetter.GetTemplateBuild(ctx, templateID, m.teamID)
	if err != nil {
		return nil, fmt.Errorf("failed to get template build: %w", err)
	}

	sandboxID := fmt.Sprintf("warmup-%s", generateShortID())
	executionID := generateShortID()
	startTime := time.Now()
	endTime := startTime.Add(m.config.KeepAliveDuration)

	sandboxResp, err := m.sandboxCreator.CreateSandbox(
		ctx,
		sandboxID,
		executionID,
		templateID,
		m.teamID,
		build,
		map[string]string{"warmup": "true"},
		map[string]string{},
		startTime,
		endTime,
		m.config.KeepAliveDuration,
		false,
		nil,
		templateID,
		false,
		nil,
		nil,
	)
	if err != nil {
		return nil, fmt.Errorf("failed to create sandbox: %w", err)
	}

	actualSandboxID := sandboxID
	if respMap, ok := sandboxResp.(map[string]interface{}); ok {
		if id, exists := respMap["sandboxID"]; exists {
			if idStr, ok := id.(string); ok && idStr != "" {
				actualSandboxID = idStr
			}
		}
		if id, exists := respMap["sandbox_id"]; exists {
			if idStr, ok := id.(string); ok && idStr != "" {
				actualSandboxID = idStr
			}
		}
	}

	return &WarmupSandbox{
		SandboxID:   actualSandboxID,
		ExecutionID: executionID,
		TemplateID:  templateID,
		BuildID:     build.ID.String(),
		EndTime:     endTime,
		CreatedAt:   startTime,
	}, nil
}

// replenishPool replenishes a single pool
func (m *Manager) replenishPool(ctx context.Context, templateID string) {
	var cfg TemplateWarmupConfig
	found := false
	for _, c := range m.config.Templates {
		if c.TemplateID == templateID {
			cfg = c
			found = true
			break
		}
	}

	if !found {
		cfg = TemplateWarmupConfig{
			TemplateID: templateID,
			PoolSize:   m.config.DefaultPoolSize,
		}
	}

	currentSize, err := m.store.GetPoolSize(ctx, templateID)
	if err != nil {
		return
	}

	if currentSize >= cfg.PoolSize {
		return
	}

	m.warmupTemplate(ctx, templateID, 1)
}

// AddOrUpdateTemplateConfig adds or updates template configuration
func (m *Manager) AddOrUpdateTemplateConfig(ctx context.Context, cfg TemplateWarmupConfig) error {
	// Validate template exists before adding configuration
	_, err := m.buildInfoGetter.GetTemplateBuild(ctx, cfg.TemplateID, m.teamID)
	if err != nil {
		return fmt.Errorf("template not found: %w", err)
	}

	m.mu.Lock()
	defer m.mu.Unlock()

	found := false
	for i, c := range m.config.Templates {
		if c.TemplateID == cfg.TemplateID {
			m.config.Templates[i] = cfg
			found = true
			break
		}
	}

	if !found {
		m.config.Templates = append(m.config.Templates, cfg)
	}

	if cfg.PoolSize == 0 {
		cfg.PoolSize = m.config.DefaultPoolSize
	}

	currentSize, err := m.store.GetPoolSize(ctx, cfg.TemplateID)
	if err != nil {
		zap.L().Warn("failed to get pool size, will still populate",
			zap.String("template_id", cfg.TemplateID),
			zap.Error(err),
		)
	}

	if currentSize < cfg.PoolSize {
		needed := cfg.PoolSize - currentSize
		zap.L().Info("populating template pool",
			zap.String("template_id", cfg.TemplateID),
			zap.Int("current_size", currentSize),
			zap.Int("target_size", cfg.PoolSize),
			zap.Int("needed", needed),
		)
		go m.warmupTemplate(m.ctx, cfg.TemplateID, needed)
	}

	return nil
}

// RemoveTemplateConfig removes template configuration
func (m *Manager) RemoveTemplateConfig(templateID string) error {
	m.mu.Lock()
	found := false
	for i, c := range m.config.Templates {
		if c.TemplateID == templateID {
			m.config.Templates = append(m.config.Templates[:i], m.config.Templates[i+1:]...)
			found = true
			break
		}
	}
	m.mu.Unlock()

	go func() {
		ctx := context.Background()

		sandboxIDs, err := m.store.GetAllSandboxIDs(ctx, templateID)
		if err != nil {
			zap.L().Warn("failed to get sandbox IDs from pool",
				zap.String("template_id", templateID),
				zap.Error(err),
			)
			return
		}

		if len(sandboxIDs) > 0 && m.sandboxDeleter != nil {
			for _, sandboxID := range sandboxIDs {
				if err := m.sandboxDeleter.DeleteSandbox(ctx, sandboxID); err != nil {
					zap.L().Warn("failed to delete sandbox",
						logger.WithSandboxID(sandboxID),
						zap.Error(err),
					)
				} else {
					zap.L().Info("deleted sandbox from E2B",
						logger.WithSandboxID(sandboxID),
					)
				}
			}
		}

		if _, err := m.store.ClearPool(ctx, templateID); err != nil {
			zap.L().Warn("failed to clear pool when removing template config",
				zap.String("template_id", templateID),
				zap.Error(err),
			)
		} else {
			zap.L().Info("cleared pool when removing template config",
				zap.String("template_id", templateID),
				zap.Int("sandbox_count", len(sandboxIDs)),
			)
		}
	}()

	if !found {
		zap.L().Info("template config not found, but pool will be cleared",
			zap.String("template_id", templateID),
		)
		return fmt.Errorf("template config not found: %s", templateID)
	}

	zap.L().Info("removed template config",
		zap.String("template_id", templateID),
	)
	return nil
}

// GetTemplateConfig gets template configuration
func (m *Manager) GetTemplateConfig(templateID string) (*TemplateWarmupConfig, error) {
	m.mu.RLock()
	defer m.mu.RUnlock()

	for _, c := range m.config.Templates {
		if c.TemplateID == templateID {
			return &c, nil
		}
	}

	return nil, fmt.Errorf("template config not found: %s", templateID)
}

// GetAllTemplateConfigs gets all template configurations
func (m *Manager) GetAllTemplateConfigs() []TemplateWarmupConfig {
	m.mu.RLock()
	defer m.mu.RUnlock()

	configs := make([]TemplateWarmupConfig, len(m.config.Templates))
	copy(configs, m.config.Templates)
	return configs
}

func generateShortID() string {
	return fmt.Sprintf("%08x", time.Now().UnixNano()&0xffffffff)
}
