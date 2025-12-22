package orchestrator

import (
	"testing"
	"time"
)

func TestGetMaxTTLNormal(t *testing.T) {
	now := time.Now()
	currentEndTime := now.Add(1 * time.Hour)
	ttl := getMaxAllowedTTL(now, now, currentEndTime, 2*time.Hour, 3*time.Hour, false)
	if ttl != 2*time.Hour {
		t.Fatalf("expected 2 hours, got %v", ttl)
	}
}

func TestGetMaxTTLMax(t *testing.T) {
	now := time.Now()
	currentEndTime := now.Add(1 * time.Hour)
	ttl := getMaxAllowedTTL(now, now, currentEndTime, 4*time.Hour, 3*time.Hour, false)
	if ttl != 3*time.Hour {
		t.Fatalf("expected 3 hours, got %v", ttl)
	}
}

func TestGetMaxTTLExpired(t *testing.T) {
	now := time.Now()
	currentEndTime := now.Add(1 * time.Hour)
	ttl := getMaxAllowedTTL(now, now.Add(-2*time.Hour), currentEndTime, 4*time.Hour, time.Hour, false)
	if ttl != 0 {
		t.Fatalf("expected 0 hours, got %v", ttl)
	}
}

func TestGetMaxTTLNoShorten(t *testing.T) {
	now := time.Now()
	// Current EndTime is 1 hour from now
	currentEndTime := now.Add(1 * time.Hour)
	// Duration is only 15 seconds (default refresh timeout)
	duration := 15 * time.Second
	// MaxInstanceLength is 3 hours
	maxInstanceLength := 3 * time.Hour
	// allowShorter is false (refresh API)
	ttl := getMaxAllowedTTL(now, now, currentEndTime, duration, maxInstanceLength, false)
	// Should preserve current TTL (1 hour) instead of shortening to 15 seconds
	if ttl != 1*time.Hour {
		t.Fatalf("expected 1 hour (preserve current), got %v", ttl)
	}
}

func TestGetMaxTTLAllowShorter(t *testing.T) {
	now := time.Now()
	currentEndTime := now.Add(1 * time.Hour)
	duration := 15 * time.Second
	maxInstanceLength := 3 * time.Hour
	// allowShorter is true (timeout API)
	ttl := getMaxAllowedTTL(now, now, currentEndTime, duration, maxInstanceLength, true)
	// Should allow shortening to 15 seconds
	if ttl != 15*time.Second {
		t.Fatalf("expected 15 seconds (allow shorter), got %v", ttl)
	}
}
