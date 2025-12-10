package warmup

import (
	"context"
	"strings"
	"time"

	"go.uber.org/zap"

	"github.com/e2b-dev/infra/packages/shared/pkg/logger"
)

// ReplenishManager manages pool replenishment
type ReplenishManager struct {
	manager           *Manager
	store             *Store
	replenishInterval time.Duration
}

// NewReplenishManager creates a new ReplenishManager
func NewReplenishManager(manager *Manager, store *Store, replenishInterval time.Duration) *ReplenishManager {
	return &ReplenishManager{
		manager:           manager,
		store:             store,
		replenishInterval: replenishInterval,
	}
}

// Start starts the replenish manager
func (r *ReplenishManager) Start(ctx context.Context) {
	ticker := time.NewTicker(r.replenishInterval)
	defer ticker.Stop()

	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			r.replenishAllPools(ctx)
		}
	}
}

// replenishAllPools replenishes all pools
func (r *ReplenishManager) replenishAllPools(ctx context.Context) {
	for _, cfg := range r.manager.config.Templates {
		go r.replenishPool(ctx, cfg)
	}
}

// replenishPool replenishes a single pool
func (r *ReplenishManager) replenishPool(ctx context.Context, cfg TemplateWarmupConfig) {
	currentSize, err := r.store.GetPoolSize(ctx, cfg.TemplateID)
	if err != nil {
		zap.L().Error("failed to get pool size",
			zap.String("template_id", cfg.TemplateID),
			zap.Error(err),
		)
		return
	}

	targetSize := cfg.PoolSize
	if targetSize == 0 {
		targetSize = r.manager.config.DefaultPoolSize
	}

	if currentSize >= targetSize {
		return
	}

	needed := targetSize - currentSize
	zap.L().Info("replenishing warmup pool",
		zap.String("template_id", cfg.TemplateID),
		zap.Int("current_size", currentSize),
		zap.Int("target_size", targetSize),
		zap.Int("needed", needed),
	)

	locked, err := r.store.TryLock(ctx, cfg.TemplateID, r.manager.config.LockTimeout)
	if err != nil {
		zap.L().Error("failed to acquire lock for replenish",
			zap.String("template_id", cfg.TemplateID),
			zap.Error(err),
		)
		return
	}

	if !locked {
		return
	}
	defer r.store.ReleaseLock(ctx, cfg.TemplateID)

	currentSize, err = r.store.GetPoolSize(ctx, cfg.TemplateID)
	if err != nil {
		return
	}

	if currentSize >= targetSize {
		return
	}

	needed = targetSize - currentSize

	for i := 0; i < needed; i++ {
		sandbox, err := r.manager.createWarmupSandbox(ctx, cfg.TemplateID)
		if err != nil {
			errMsg := err.Error()
			// Check if template not found - if so, remove config and stop replenishing
			if strings.Contains(errMsg, "template not found") ||
				strings.Contains(errMsg, "not found") ||
				strings.Contains(errMsg, "404") {
				zap.L().Warn("template not found during replenish, removing config",
					zap.String("template_id", cfg.TemplateID),
					zap.Error(err),
				)
				// Remove the template config to stop future replenish attempts
				_ = r.manager.RemoveTemplateConfig(cfg.TemplateID)
				return
			}

			zap.L().Error("failed to create warmup sandbox for replenish",
				zap.String("template_id", cfg.TemplateID),
				zap.Error(err),
			)
			continue
		}

		if err := r.store.AddToPool(ctx, cfg.TemplateID, sandbox.SandboxID, sandbox.EndTime); err != nil {
			zap.L().Error("failed to add sandbox to pool",
				logger.WithSandboxID(sandbox.SandboxID),
				zap.Error(err),
			)
		}
	}
}
