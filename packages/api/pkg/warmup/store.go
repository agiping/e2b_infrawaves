package warmup

import (
	"context"
	"fmt"
	"time"

	"github.com/google/uuid"
	"github.com/redis/go-redis/v9"
	"go.uber.org/zap"
)

const (
	keyPrefixPool  = "warmup:pool:"
	keyPrefixTTL   = "warmup:ttl:"
	keyPrefixLock  = "warmup:lock:"
	keyPrefixStats = "warmup:stats:"
)

// Store provides Redis storage layer for warmup pools
type Store struct {
	redisClient redis.UniversalClient
}

// NewStore creates a new Store instance
func NewStore(redisClient redis.UniversalClient) *Store {
	return &Store{
		redisClient: redisClient,
	}
}

func (s *Store) getPoolKey(templateID string) string {
	return keyPrefixPool + templateID
}

func (s *Store) getTTLKey(sandboxID string) string {
	return keyPrefixTTL + sandboxID
}

func (s *Store) getLockKey(templateID string) string {
	return keyPrefixLock + templateID
}

func (s *Store) getStatsKey(templateID string) string {
	return keyPrefixStats + templateID
}

// TryLock attempts to acquire a distributed lock
func (s *Store) TryLock(ctx context.Context, templateID string, timeout time.Duration) (bool, error) {
	if s.redisClient == nil {
		return false, fmt.Errorf("redis client is not initialized")
	}

	lockKey := s.getLockKey(templateID)
	result, err := s.redisClient.SetNX(ctx, lockKey, uuid.New().String(), timeout).Result()
	if err != nil {
		return false, fmt.Errorf("failed to acquire lock: %w", err)
	}

	return result, nil
}

// ReleaseLock releases the distributed lock
func (s *Store) ReleaseLock(ctx context.Context, templateID string) error {
	if s.redisClient == nil {
		return nil
	}

	lockKey := s.getLockKey(templateID)
	return s.redisClient.Del(ctx, lockKey).Err()
}

// AddToPool adds a sandbox to the pool
func (s *Store) AddToPool(ctx context.Context, templateID string, sandboxID string, endTime time.Time) error {
	if s.redisClient == nil {
		return fmt.Errorf("redis client is not initialized")
	}

	poolKey := s.getPoolKey(templateID)
	ttlKey := s.getTTLKey(sandboxID)

	pipe := s.redisClient.Pipeline()

	pipe.ZAdd(ctx, poolKey, redis.Z{
		Score:  float64(endTime.Unix()),
		Member: sandboxID,
	})

	pipe.HSet(ctx, ttlKey,
		"end_time", endTime.Format(time.RFC3339),
		"template_id", templateID,
		"created_at", time.Now().Format(time.RFC3339),
		"ready", "false",
	)

	pipe.HIncrBy(ctx, s.getStatsKey(templateID), "available", 1)

	_, err := pipe.Exec(ctx)
	if err != nil {
		return fmt.Errorf("failed to add sandbox to pool: %w", err)
	}

	return nil
}

// PopFromPool pops a sandbox from the pool
func (s *Store) PopFromPool(ctx context.Context, templateID string) (sandboxID string, endTime time.Time, err error) {
	if s.redisClient == nil {
		return "", time.Time{}, fmt.Errorf("redis client is not initialized")
	}

	poolKey := s.getPoolKey(templateID)
	now := time.Now().Unix()

	members, err := s.redisClient.ZRangeByScoreWithScores(ctx, poolKey, &redis.ZRangeBy{
		Min: fmt.Sprintf("(%d", now),
		Max: "+inf",
	}).Result()
	if err != nil {
		if err == redis.Nil {
			return "", time.Time{}, ErrPoolEmpty
		}
		return "", time.Time{}, fmt.Errorf("failed to get sandboxes from pool: %w", err)
	}

	if len(members) == 0 {
		return "", time.Time{}, ErrPoolEmpty
	}

	var readySandboxID string
	var readyEndTime time.Time
	var earliestSandboxID string
	var earliestEndTime time.Time
	var earliestCreatedAt time.Time
	earliestFound := false

	for _, member := range members {
		sandboxID := member.Member.(string)
		endTimeUnix := int64(member.Score)

		ttlKey := s.getTTLKey(sandboxID)

		ready, err := s.redisClient.HGet(ctx, ttlKey, "ready").Result()
		if err != nil && err != redis.Nil {
			continue
		}

		createdAtStr, err := s.redisClient.HGet(ctx, ttlKey, "created_at").Result()
		if err != nil && err != redis.Nil {
			continue
		}

		if ready == "true" {
			if readySandboxID == "" {
				readySandboxID = sandboxID
				readyEndTime = time.Unix(endTimeUnix, 0)
			}
		} else {
			if createdAtStr != "" {
				createdAt, parseErr := time.Parse(time.RFC3339, createdAtStr)
				if parseErr == nil {
					if !earliestFound || createdAt.Before(earliestCreatedAt) {
						earliestSandboxID = sandboxID
						earliestEndTime = time.Unix(endTimeUnix, 0)
						earliestCreatedAt = createdAt
						earliestFound = true
					}
				}
			}
		}
	}

	var selectedSandboxID string
	var selectedEndTime time.Time

	if readySandboxID != "" {
		selectedSandboxID = readySandboxID
		selectedEndTime = readyEndTime
	} else if earliestFound {
		selectedSandboxID = earliestSandboxID
		selectedEndTime = earliestEndTime
	} else {
		return "", time.Time{}, ErrPoolEmpty
	}

	pipe := s.redisClient.Pipeline()
	pipe.ZRem(ctx, poolKey, selectedSandboxID)
	pipe.Del(ctx, s.getTTLKey(selectedSandboxID))
	pipe.HIncrBy(ctx, s.getStatsKey(templateID), "available", -1)
	_, err = pipe.Exec(ctx)
	if err != nil {
		return "", time.Time{}, fmt.Errorf("failed to remove sandbox from pool: %w", err)
	}

	return selectedSandboxID, selectedEndTime, nil
}

// GetSandboxTTL gets the TTL information for a sandbox
func (s *Store) GetSandboxTTL(ctx context.Context, sandboxID string) (templateID string, endTime time.Time, err error) {
	if s.redisClient == nil {
		return "", time.Time{}, fmt.Errorf("redis client is not initialized")
	}

	ttlKey := s.getTTLKey(sandboxID)
	data, err := s.redisClient.HGetAll(ctx, ttlKey).Result()
	if err != nil {
		return "", time.Time{}, fmt.Errorf("failed to get TTL: %w", err)
	}

	if len(data) == 0 {
		return "", time.Time{}, ErrSandboxNotFound
	}

	templateID = data["template_id"]
	endTimeStr := data["end_time"]

	endTime, err = time.Parse(time.RFC3339, endTimeStr)
	if err != nil {
		return "", time.Time{}, fmt.Errorf("failed to parse end_time: %w", err)
	}

	return templateID, endTime, nil
}

// GetSandboxReadyStatus gets the ready status of a sandbox
func (s *Store) GetSandboxReadyStatus(ctx context.Context, sandboxID string) (bool, error) {
	if s.redisClient == nil {
		return false, fmt.Errorf("redis client is not initialized")
	}

	ttlKey := s.getTTLKey(sandboxID)
	ready, err := s.redisClient.HGet(ctx, ttlKey, "ready").Result()
	if err != nil {
		if err == redis.Nil {
			return false, ErrSandboxNotFound
		}
		return false, fmt.Errorf("failed to get ready status: %w", err)
	}

	return ready == "true", nil
}

// MarkSandboxReady marks a sandbox as ready in the pool
func (s *Store) MarkSandboxReady(ctx context.Context, sandboxID string) error {
	if s.redisClient == nil {
		return fmt.Errorf("redis client is not initialized")
	}

	ttlKey := s.getTTLKey(sandboxID)

	exists, err := s.redisClient.Exists(ctx, ttlKey).Result()
	if err != nil {
		return fmt.Errorf("failed to check sandbox existence: %w", err)
	}
	if exists == 0 {
		return ErrSandboxNotFound
	}

	err = s.redisClient.HSet(ctx, ttlKey, "ready", "true").Err()
	if err != nil {
		return fmt.Errorf("failed to mark sandbox as ready: %w", err)
	}

	return nil
}

// DeleteSandbox removes a sandbox from the pool
func (s *Store) DeleteSandbox(ctx context.Context, templateID, sandboxID string) error {
	if s.redisClient == nil {
		return nil
	}

	poolKey := s.getPoolKey(templateID)
	ttlKey := s.getTTLKey(sandboxID)

	pipe := s.redisClient.Pipeline()
	pipe.ZRem(ctx, poolKey, sandboxID)
	pipe.Del(ctx, ttlKey)
	pipe.HIncrBy(ctx, s.getStatsKey(templateID), "available", -1)

	_, err := pipe.Exec(ctx)
	return err
}

// UpdateSandboxEndTime updates the EndTime of a sandbox
func (s *Store) UpdateSandboxEndTime(ctx context.Context, templateID, sandboxID string, newEndTime time.Time) error {
	if s.redisClient == nil {
		return fmt.Errorf("redis client is not initialized")
	}

	poolKey := s.getPoolKey(templateID)
	ttlKey := s.getTTLKey(sandboxID)

	pipe := s.redisClient.Pipeline()
	pipe.ZAdd(ctx, poolKey, redis.Z{
		Score:  float64(newEndTime.Unix()),
		Member: sandboxID,
	})
	pipe.HSet(ctx, ttlKey, "end_time", newEndTime.Format(time.RFC3339))

	_, err := pipe.Exec(ctx)
	return err
}

// GetPoolSize gets the current pool size
func (s *Store) GetPoolSize(ctx context.Context, templateID string) (int, error) {
	if s.redisClient == nil {
		return 0, fmt.Errorf("redis client is not initialized")
	}

	poolKey := s.getPoolKey(templateID)
	now := time.Now().Unix()

	count, err := s.redisClient.ZCount(ctx, poolKey, fmt.Sprintf("(%d", now), "+inf").Result()
	if err != nil {
		return 0, err
	}

	return int(count), nil
}

// GetAllSandboxIDs gets all non-expired sandbox IDs from the pool (for keep-alive)
func (s *Store) GetAllSandboxIDs(ctx context.Context, templateID string) ([]string, error) {
	if s.redisClient == nil {
		return nil, fmt.Errorf("redis client is not initialized")
	}

	poolKey := s.getPoolKey(templateID)
	now := time.Now().Unix()

	members, err := s.redisClient.ZRangeByScore(ctx, poolKey, &redis.ZRangeBy{
		Min: fmt.Sprintf("(%d", now),
		Max: "+inf",
	}).Result()
	if err != nil {
		return nil, err
	}

	return members, nil
}

// SandboxInfo contains sandbox information
type SandboxInfo struct {
	SandboxID string    `json:"sandbox_id"`
	EndTime   time.Time `json:"end_time"`
	ExpiresIn int64     `json:"expires_in"`
}

// GetAllSandboxInfos gets all non-expired sandbox details from the pool
func (s *Store) GetAllSandboxInfos(ctx context.Context, templateID string) ([]SandboxInfo, error) {
	if s.redisClient == nil {
		return nil, fmt.Errorf("redis client is not initialized")
	}

	poolKey := s.getPoolKey(templateID)
	now := time.Now().Unix()

	members, err := s.redisClient.ZRangeByScoreWithScores(ctx, poolKey, &redis.ZRangeBy{
		Min: fmt.Sprintf("(%d", now),
		Max: "+inf",
	}).Result()
	if err != nil {
		return nil, err
	}

	infos := make([]SandboxInfo, 0, len(members))
	for _, member := range members {
		endTime := time.Unix(int64(member.Score), 0)
		expiresIn := int64(member.Score) - now
		if expiresIn < 0 {
			expiresIn = 0
		}

		infos = append(infos, SandboxInfo{
			SandboxID: member.Member.(string),
			EndTime:   endTime,
			ExpiresIn: expiresIn,
		})
	}

	return infos, nil
}

// RemoveSandboxFromPool removes a sandbox from the pool without deleting TTL
func (s *Store) RemoveSandboxFromPool(ctx context.Context, templateID, sandboxID string) error {
	if s.redisClient == nil {
		return fmt.Errorf("redis client is not initialized")
	}

	poolKey := s.getPoolKey(templateID)
	statsKey := s.getStatsKey(templateID)

	pipe := s.redisClient.Pipeline()
	pipe.ZRem(ctx, poolKey, sandboxID)
	pipe.HIncrBy(ctx, statsKey, "available", -1)

	_, err := pipe.Exec(ctx)
	return err
}

// CleanExpiredSandboxes cleans up expired sandboxes
func (s *Store) CleanExpiredSandboxes(ctx context.Context, templateID string) error {
	if s.redisClient == nil {
		return nil
	}

	poolKey := s.getPoolKey(templateID)
	now := time.Now().Unix()

	expired, err := s.redisClient.ZRangeByScore(ctx, poolKey, &redis.ZRangeBy{
		Min: "-inf",
		Max: fmt.Sprintf("%d", now),
	}).Result()
	if err != nil {
		return err
	}

	for _, sandboxID := range expired {
		s.DeleteSandbox(ctx, templateID, sandboxID)
	}

	return nil
}

// ClearPool clears the pool for a specific template
func (s *Store) ClearPool(ctx context.Context, templateID string) ([]string, error) {
	poolKey := s.getPoolKey(templateID)
	statsKey := s.getStatsKey(templateID)

	sandboxIDs, err := s.redisClient.ZRange(ctx, poolKey, 0, -1).Result()
	if err != nil {
		return nil, fmt.Errorf("failed to get sandbox IDs from pool: %w", err)
	}

	if len(sandboxIDs) == 0 {
		return nil, nil
	}

	pipe := s.redisClient.Pipeline()

	for _, sandboxID := range sandboxIDs {
		pipe.ZRem(ctx, poolKey, sandboxID)
		ttlKey := s.getTTLKey(sandboxID)
		pipe.Del(ctx, ttlKey)
	}

	pipe.HSet(ctx, statsKey, "available", 0)

	if _, err := pipe.Exec(ctx); err != nil {
		return nil, fmt.Errorf("failed to clear pool: %w", err)
	}

	zap.L().Info("cleared pool",
		zap.String("template_id", templateID),
		zap.Int("sandbox_count", len(sandboxIDs)),
	)
	return sandboxIDs, nil
}

// ClearAllPools clears all pools
func (s *Store) ClearAllPools(ctx context.Context, templateIDs []string) error {
	for _, templateID := range templateIDs {
		poolKey := s.getPoolKey(templateID)
		statsKey := s.getStatsKey(templateID)

		sandboxIDs, err := s.redisClient.ZRange(ctx, poolKey, 0, -1).Result()
		if err != nil {
			zap.L().Warn("failed to get sandbox IDs from pool",
				zap.String("template_id", templateID),
				zap.Error(err),
			)
			continue
		}

		if len(sandboxIDs) == 0 {
			continue
		}

		pipe := s.redisClient.Pipeline()

		for _, sandboxID := range sandboxIDs {
			pipe.ZRem(ctx, poolKey, sandboxID)
			ttlKey := s.getTTLKey(sandboxID)
			pipe.Del(ctx, ttlKey)
		}

		pipe.HSet(ctx, statsKey, "available", 0)

		if _, err := pipe.Exec(ctx); err != nil {
			zap.L().Warn("failed to clear pool",
				zap.String("template_id", templateID),
				zap.Error(err),
			)
			continue
		}

		zap.L().Info("cleared pool",
			zap.String("template_id", templateID),
			zap.Int("sandbox_count", len(sandboxIDs)),
		)
	}
	return nil
}

var (
	ErrPoolEmpty       = fmt.Errorf("pool is empty")
	ErrSandboxNotFound = fmt.Errorf("sandbox not found")
)
