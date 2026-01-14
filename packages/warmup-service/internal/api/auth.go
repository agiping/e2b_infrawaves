package api

import (
	"context"
	"fmt"
	"net/http"

	sqlcdb "github.com/e2b-dev/infra/packages/db/client"
	"github.com/e2b-dev/infra/packages/shared/pkg/keys"
	"github.com/google/uuid"
)

// TeamInfo contains team information
type TeamInfo struct {
	ID   uuid.UUID
	Name string
}

// AuthService handles API key authentication
type AuthService struct {
	sqlcDB *sqlcdb.Client
}

// NewAuthService creates a new AuthService
func NewAuthService(sqlcDB *sqlcdb.Client) *AuthService {
	return &AuthService{
		sqlcDB: sqlcDB,
	}
}

// GetTeamFromAPIKey extracts API key from request and returns team info
func (a *AuthService) GetTeamFromAPIKey(ctx context.Context, apiKey string) (*TeamInfo, error) {
	if apiKey == "" {
		return nil, fmt.Errorf("API key is required")
	}

	hashedApiKey, err := keys.VerifyKey(keys.ApiKeyPrefix, apiKey)
	if err != nil {
		return nil, fmt.Errorf("failed to verify api key: %w", err)
	}

	result, err := a.sqlcDB.GetTeamWithTierByAPIKeyWithUpdateLastUsed(ctx, hashedApiKey)
	if err != nil {
		return nil, fmt.Errorf("failed to get team from API key: %w", err)
	}

	// Validate team is not banned or blocked
	if result.Team.IsBanned {
		return nil, fmt.Errorf("team is banned")
	}
	if result.Team.IsBlocked {
		return nil, fmt.Errorf("team is blocked")
	}

	return &TeamInfo{
		ID:   result.Team.ID,
		Name: result.Team.Name,
	}, nil
}

// ExtractAPIKeyFromRequest extracts API key from request headers
func ExtractAPIKeyFromRequest(r *http.Request) string {
	// Try X-API-Key header first
	apiKey := r.Header.Get("X-API-Key")
	if apiKey != "" {
		return apiKey
	}

	// Try query parameter as fallback
	apiKey = r.URL.Query().Get("api_key")
	return apiKey
}

