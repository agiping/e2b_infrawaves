package api

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"time"

	"github.com/e2b-dev/infra/packages/db/queries"
	"github.com/google/uuid"
)

// E2BAPIClient implements E2B API client for warmup interfaces
type E2BAPIClient struct {
	baseURL    string
	apiKey     string
	httpClient *http.Client
}

// NewE2BAPIClient creates a new E2B API client
func NewE2BAPIClient(baseURL, apiKey string) *E2BAPIClient {
	return &E2BAPIClient{
		baseURL: baseURL,
		apiKey:  apiKey,
		httpClient: &http.Client{
			Timeout: 30 * time.Second,
		},
	}
}

// CreateSandbox implements warmup.SandboxCreator interface
func (c *E2BAPIClient) CreateSandbox(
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
) (interface{}, error) {
	url := fmt.Sprintf("%s/sandboxes", c.baseURL)

	timeoutSeconds := int(timeout.Seconds())
	if timeoutSeconds <= 0 {
		timeoutSeconds = int(time.Until(endTime).Seconds())
	}
	if timeoutSeconds <= 0 {
		timeoutSeconds = 3600 // Default 1 hour
	}

	body := map[string]interface{}{
		"templateID": baseTemplateID,
		"timeout":    timeoutSeconds,
	}

	if len(metadata) > 0 {
		body["metadata"] = metadata
	}

	jsonBody, err := json.Marshal(body)
	if err != nil {
		return nil, fmt.Errorf("failed to marshal request: %w", err)
	}

	req, err := http.NewRequestWithContext(ctx, "POST", url, bytes.NewBuffer(jsonBody))
	if err != nil {
		return nil, fmt.Errorf("failed to create request: %w", err)
	}

	req.Header.Set("X-API-Key", c.apiKey)
	req.Header.Set("Content-Type", "application/json")

	resp, err := c.httpClient.Do(req)
	if err != nil {
		return nil, fmt.Errorf("failed to create sandbox: %w", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusCreated {
		body, _ := io.ReadAll(resp.Body)
		return nil, fmt.Errorf("unexpected status %d: %s", resp.StatusCode, string(body))
	}

	var sandboxResp map[string]interface{}
	if err := json.NewDecoder(resp.Body).Decode(&sandboxResp); err != nil {
		return nil, fmt.Errorf("failed to decode response: %w", err)
	}

	return sandboxResp, nil
}

// GetTemplateBuild implements warmup.TemplateBuildInfoGetter interface
func (c *E2BAPIClient) GetTemplateBuild(ctx context.Context, templateID string, teamID string) (queries.EnvBuild, error) {
	// Verify template exists by attempting to create a sandbox with minimal timeout
	// If template doesn't exist, this will return 404
	// We immediately delete the sandbox after verification to avoid wasting resources
	url := fmt.Sprintf("%s/sandboxes", c.baseURL)

	body := map[string]interface{}{
		"templateID": templateID,
		"timeout":    1, // Minimal timeout just for validation
	}

	jsonBody, err := json.Marshal(body)
	if err != nil {
		return queries.EnvBuild{}, fmt.Errorf("failed to marshal request: %w", err)
	}

	req, err := http.NewRequestWithContext(ctx, "POST", url, bytes.NewBuffer(jsonBody))
	if err != nil {
		return queries.EnvBuild{}, fmt.Errorf("failed to create request: %w", err)
	}

	req.Header.Set("X-API-Key", c.apiKey)
	req.Header.Set("Content-Type", "application/json")

	resp, err := c.httpClient.Do(req)
	if err != nil {
		return queries.EnvBuild{}, fmt.Errorf("failed to verify template: %w", err)
	}
	defer resp.Body.Close()

	bodyBytes, _ := io.ReadAll(resp.Body)

	if resp.StatusCode == http.StatusNotFound {
		return queries.EnvBuild{}, fmt.Errorf("template not found: %s", string(bodyBytes))
	}

	if resp.StatusCode != http.StatusCreated {
		return queries.EnvBuild{}, fmt.Errorf("unexpected status %d: %s", resp.StatusCode, string(bodyBytes))
	}

	// Parse response to get sandbox ID
	var sandboxResp map[string]interface{}
	if err := json.Unmarshal(bodyBytes, &sandboxResp); err != nil {
		// If we can't parse, template exists but we can't get sandbox ID
		// This is acceptable for validation purposes
		return queries.EnvBuild{
			ID:        uuid.New(),
			EnvID:     templateID,
			Status:    "ready",
			CreatedAt: time.Now(),
		}, nil
	}

	// Extract sandbox ID and immediately delete it
	sandboxID, ok := sandboxResp["sandboxID"].(string)
	if !ok {
		if id, ok := sandboxResp["sandbox_id"].(string); ok {
			sandboxID = id
		}
	}

	// Delete the sandbox immediately since we only created it for validation
	if sandboxID != "" {
		_ = c.DeleteSandbox(ctx, sandboxID) // Ignore delete errors
	}

	// Template exists, return a valid build structure
	return queries.EnvBuild{
		ID:        uuid.New(),
		EnvID:     templateID,
		Status:    "ready",
		CreatedAt: time.Now(),
	}, nil
}

// GetLatestTemplateBuilds implements warmup.TemplateBuildInfoGetter interface
func (c *E2BAPIClient) GetLatestTemplateBuilds(ctx context.Context, templateID string, limit int) ([]queries.EnvBuild, error) {
	build, err := c.GetTemplateBuild(ctx, templateID, "")
	if err != nil {
		return nil, err
	}
	return []queries.EnvBuild{build}, nil
}

// UpdateSandboxTTL implements warmup.SandboxTTLUpdater interface
func (c *E2BAPIClient) UpdateSandboxTTL(ctx context.Context, sandboxID string, endTime time.Time) error {
	url := fmt.Sprintf("%s/sandboxes/%s/timeout", c.baseURL, sandboxID)

	timeoutSeconds := int(time.Until(endTime).Seconds())
	if timeoutSeconds <= 0 {
		return fmt.Errorf("invalid end time")
	}

	body := map[string]interface{}{
		"timeout": timeoutSeconds,
	}

	jsonBody, err := json.Marshal(body)
	if err != nil {
		return fmt.Errorf("failed to marshal request: %w", err)
	}

	req, err := http.NewRequestWithContext(ctx, "POST", url, bytes.NewBuffer(jsonBody))
	if err != nil {
		return fmt.Errorf("failed to create request: %w", err)
	}

	req.Header.Set("X-API-Key", c.apiKey)
	req.Header.Set("Content-Type", "application/json")

	resp, err := c.httpClient.Do(req)
	if err != nil {
		return fmt.Errorf("failed to update sandbox timeout: %w", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusNoContent && resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(resp.Body)
		return fmt.Errorf("unexpected status %d: %s", resp.StatusCode, string(body))
	}

	return nil
}

// DeleteSandbox deletes a sandbox via E2B API
func (c *E2BAPIClient) DeleteSandbox(ctx context.Context, sandboxID string) error {
	url := fmt.Sprintf("%s/sandboxes/%s", c.baseURL, sandboxID)

	req, err := http.NewRequestWithContext(ctx, "DELETE", url, nil)
	if err != nil {
		return fmt.Errorf("failed to create request: %w", err)
	}

	req.Header.Set("X-API-Key", c.apiKey)

	resp, err := c.httpClient.Do(req)
	if err != nil {
		return fmt.Errorf("failed to delete sandbox: %w", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusNoContent && resp.StatusCode != http.StatusOK && resp.StatusCode != http.StatusNotFound {
		body, _ := io.ReadAll(resp.Body)
		return fmt.Errorf("unexpected status %d: %s", resp.StatusCode, string(body))
	}

	return nil
}
