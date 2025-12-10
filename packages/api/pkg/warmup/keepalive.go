package warmup

import (
	"context"
	"strings"
	"time"

	"go.uber.org/zap"

	"github.com/e2b-dev/infra/packages/shared/pkg/logger"
)

// KeepAliveManager manages keep-alive for warmup sandboxes
type KeepAliveManager struct {
	manager         *Manager
	store           *Store
	refreshInterval time.Duration
}

// NewKeepAliveManager creates a new KeepAliveManager
func NewKeepAliveManager(manager *Manager, store *Store, refreshInterval time.Duration) *KeepAliveManager {
	return &KeepAliveManager{
		manager:         manager,
		store:           store,
		refreshInterval: refreshInterval,
	}
}

// Start starts the keep-alive manager
func (k *KeepAliveManager) Start(ctx context.Context) {
	ticker := time.NewTicker(k.refreshInterval)
	defer ticker.Stop()

	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			k.refreshAllPools(ctx)
		}
	}
}

// refreshAllPools refreshes all pools
func (k *KeepAliveManager) refreshAllPools(ctx context.Context) {
	for _, cfg := range k.manager.config.Templates {
		go k.refreshPool(ctx, cfg.TemplateID, cfg.KeepAliveDuration)
	}
}

// refreshPool refreshes a single pool
func (k *KeepAliveManager) refreshPool(ctx context.Context, templateID string, keepAliveDuration time.Duration) {
	if keepAliveDuration == 0 {
		keepAliveDuration = k.manager.config.KeepAliveDuration
	}

	now := time.Now()
	newEndTime := now.Add(keepAliveDuration)
	refreshThreshold := 10 * time.Minute

	sandboxIDs, err := k.store.GetAllSandboxIDs(ctx, templateID)
	if err != nil {
		zap.L().Error("failed to get sandbox IDs from pool",
			zap.String("template_id", templateID),
			zap.Error(err),
		)
		return
	}

	for _, sandboxID := range sandboxIDs {
		_, endTime, err := k.store.GetSandboxTTL(ctx, sandboxID)
		if err != nil {
			zap.L().Warn("failed to get sandbox TTL",
				logger.WithSandboxID(sandboxID),
				zap.Error(err),
			)
			continue
		}

		timeUntilExpiry := endTime.Sub(now)
		if timeUntilExpiry < refreshThreshold {
			if err := k.manager.ttlUpdater.UpdateSandboxTTL(ctx, sandboxID, newEndTime); err != nil {
				errStr := err.Error()
				if strings.Contains(errStr, "404") || strings.Contains(errStr, "not found") {
					zap.L().Info("sandbox not found, removing from pool",
						zap.String("template_id", templateID),
						logger.WithSandboxID(sandboxID),
					)
				} else {
					zap.L().Warn("failed to refresh warmup sandbox TTL",
						zap.String("template_id", templateID),
						logger.WithSandboxID(sandboxID),
						zap.Error(err),
					)
				}
				k.store.DeleteSandbox(ctx, templateID, sandboxID)
				continue
			}

			if err := k.store.UpdateSandboxEndTime(ctx, templateID, sandboxID, newEndTime); err != nil {
				zap.L().Warn("failed to update sandbox end time in store",
					logger.WithSandboxID(sandboxID),
					zap.Error(err),
				)
			}
		}

		if endTime.Before(now) {
			zap.L().Info("warmup sandbox expired, removing from pool",
				zap.String("template_id", templateID),
				logger.WithSandboxID(sandboxID),
			)
			k.store.DeleteSandbox(ctx, templateID, sandboxID)
		}
	}

	k.store.CleanExpiredSandboxes(ctx, templateID)
}
