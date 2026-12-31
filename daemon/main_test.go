package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/steveyegge/beads"
)

type mockStorage struct {
	beads.Storage
	mockSearchIssues func(ctx context.Context, query string, filter beads.IssueFilter) ([]*beads.Issue, error)
}

func (m *mockStorage) SearchIssues(ctx context.Context, query string, filter beads.IssueFilter) ([]*beads.Issue, error) {
	if m.mockSearchIssues != nil {
		return m.mockSearchIssues(ctx, query, filter)
	}
	return nil, nil
}

func TestPingMethod(t *testing.T) {
	// Set up output capture
	var buf bytes.Buffer
	outputWriter = &buf

	ctx := t.Context()
	req := Request{
		Method: "ping",
		ID:     42,
	}

	dispatchRequest(ctx, nil, req)

	var resp Response
	if err := json.Unmarshal(buf.Bytes(), &resp); err != nil {
		t.Fatalf("Failed to unmarshal response: %v. Output: %q", err, buf.String())
	}

	if resp.JSONRPC != "2.0" {
		t.Errorf("Expected jsonrpc 2.0, got %s", resp.JSONRPC)
	}

	if resp.ID != 42 {
		t.Errorf("Expected ID 42, got %d", resp.ID)
	}

	if resp.Result != "pong" {
		t.Errorf("Expected Result 'pong', got %v", resp.Result)
	}
}

func TestGraphMethod(t *testing.T) {
	var buf bytes.Buffer
	outputWriter = &buf

	mockIssues := []*beads.Issue{
		{
			ID:        "issue-1",
			Title:     "Test Issue",
			Status:    "open",
			Priority:  1,
			IssueType: "task",
		},
	}

	storage := &mockStorage{
		mockSearchIssues: func(ctx context.Context, query string, filter beads.IssueFilter) ([]*beads.Issue, error) {
			if !filter.IncludeDependencies {
				t.Errorf("Expected IncludeDependencies to be true")
			}
			return mockIssues, nil
		},
	}

	ctx := t.Context()
	req := Request{
		Method: "graph",
		ID:     99,
	}

	dispatchRequest(ctx, storage, req)

	var resp Response
	if err := json.Unmarshal(buf.Bytes(), &resp); err != nil {
		t.Fatalf("Failed to unmarshal response: %v. Output: %q", err, buf.String())
	}

	if resp.ID != 99 {
		t.Errorf("Expected ID 99, got %d", resp.ID)
	}

	// Result should contain the issues
	resultBytes, err := json.Marshal(resp.Result)
	if err != nil {
		t.Fatalf("Failed to marshal result: %v", err)
	}

	var parsedIssues []beads.Issue
	if err := json.Unmarshal(resultBytes, &parsedIssues); err != nil {
		t.Fatalf("Failed to unmarshal result issues: %v", err)
	}

	if len(parsedIssues) != 1 {
		t.Fatalf("Expected 1 issue in result, got %d", len(parsedIssues))
	}

	if parsedIssues[0].ID != "issue-1" {
		t.Errorf("Expected issue ID 'issue-1', got %s", parsedIssues[0].ID)
	}
}

func TestSanitizeEnvValue(t *testing.T) {
	tests := []struct {
		input    string
		expected string
	}{
		{"normal-actor", "normal-actor"},
		{"actor\nwith\nnewlines", "actorwithnewlines"},
		{"actor\rwith\rcarriage", "actorwithcarriage"},
		{"actor\x00with\x00nulls", "actorwithnulls"},
		{"actor\n\r\x00mixed", "actormixed"},
	}

	for _, tc := range tests {
		got := sanitizeEnvValue(tc.input)
		if got != tc.expected {
			t.Errorf("sanitizeEnvValue(%q) = %q; want %q", tc.input, got, tc.expected)
		}
	}
}

func TestParseSchemaVersionMismatchError(t *testing.T) {
	err := fmt.Errorf("schema version mismatch: database is at v54, binary knows up to v53 (1 migration ahead)")
	dbVer, binVer, ok := parseSchemaVersionMismatchError(err)
	if !ok {
		t.Fatalf("parseSchemaVersionMismatchError(%v) returned ok=false, want true", err)
	}
	if dbVer != "v54" || binVer != "v53" {
		t.Errorf("parseSchemaVersionMismatchError(%v) = (%q, %q), want (%q, %q)", err, dbVer, binVer, "v54", "v53")
	}
}

func TestParseSchemaBehindError(t *testing.T) {
	tests := []struct {
		name        string
		errText     string
		wantDB      string
		wantBin     string
		wantPending int
	}{
		{
			name:        "legacy_readonly",
			errText:     "schema version mismatch: database is at v52, binary expects v54, and the read-only open cannot migrate it; run any bd write command...",
			wantDB:      "v52",
			wantBin:     "v54",
			wantPending: 2,
		},
		{
			name:        "v15_explicit_consent",
			errText:     "database schema is at v74; this bd requires v75 (1 pending migration(s)), and bd no longer migrates a database without explicit consent",
			wantDB:      "v74",
			wantBin:     "v75",
			wantPending: 1,
		},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			err := fmt.Errorf("%s", tc.errText)
			pending, dbVer, binVer, ok := parseSchemaBehindError(err)
			if !ok {
				t.Fatalf("parseSchemaBehindError(%v) returned ok=false, want true", err)
			}
			if dbVer != tc.wantDB || binVer != tc.wantBin {
				t.Errorf("parseSchemaBehindError(%v) = (%q, %q), want (%q, %q)", err, dbVer, binVer, tc.wantDB, tc.wantBin)
			}
			if pending != tc.wantPending {
				t.Errorf("parseSchemaBehindError(%v) pending = %d, want %d", err, pending, tc.wantPending)
			}
		})
	}
}

func TestFormatDatabaseOpenError(t *testing.T) {
	var buf bytes.Buffer
	outputWriter = &buf

	err := fmt.Errorf("schema version mismatch: database is at v55, binary knows up to v54 (1 migration ahead)")
	msg := formatDatabaseOpenError(err)

	expectedRec := "Please rebuild Watcher ('make update-bd && make install') or obtain a newer version of Watcher."
	if !strings.Contains(msg, expectedRec) {
		t.Errorf("Expected msg to contain recommendation %q, got %q", expectedRec, msg)
	}

	var notif schemaVersionMismatchNotification
	if err := json.Unmarshal(buf.Bytes(), &notif); err != nil {
		t.Fatalf("Failed to unmarshal notification: %v. Output: %q", err, buf.String())
	}
	if notif.Method != "schema_version_mismatch" {
		t.Errorf("Expected method schema_version_mismatch, got %s", notif.Method)
	}
	if !strings.Contains(notif.Params.Recommendation, "obtain a newer version of Watcher") {
		t.Errorf("Expected recommendation in notification to mention newer version, got %q", notif.Params.Recommendation)
	}
}

func TestFormatDatabaseOpenError_BehindLocal(t *testing.T) {
	var buf bytes.Buffer
	outputWriter = &buf

	err := fmt.Errorf("schema version mismatch: database is at v52, binary expects v54, and the read-only open cannot migrate it; run any bd write command...")
	_ = formatDatabaseOpenError(err)

	var notif schemaMigrationNotification
	if err := json.Unmarshal(buf.Bytes(), &notif); err != nil {
		t.Fatalf("Failed to unmarshal notification: %v. Output: %q", err, buf.String())
	}
	if notif.Method != "schema_migration_required" {
		t.Errorf("Expected method schema_migration_required, got %s", notif.Method)
	}
	if notif.Params.Mode != "local" {
		t.Errorf("Expected mode 'local', got %s", notif.Params.Mode)
	}
	if len(notif.Params.Commands) != 1 || notif.Params.Commands[0] != "bd migrate schema" {
		t.Errorf("Expected exact single command 'bd migrate schema', got %v", notif.Params.Commands)
	}
	if notif.Params.Pending != 2 {
		t.Errorf("Expected pending to be 2, got %d", notif.Params.Pending)
	}
}

func TestFormatDatabaseOpenError_BehindRemote(t *testing.T) {
	var buf bytes.Buffer
	outputWriter = &buf

	err := fmt.Errorf("refusing to auto-apply 4 pending schema migrations to a remote-backed database (v49 -> v53): migrating clones independently...")
	_ = formatDatabaseOpenError(err)

	var notif schemaMigrationNotification
	if err := json.Unmarshal(buf.Bytes(), &notif); err != nil {
		t.Fatalf("Failed to unmarshal notification: %v. Output: %q", err, buf.String())
	}
	if notif.Method != "schema_migration_required" {
		t.Errorf("Expected method schema_migration_required, got %s", notif.Method)
	}
	if notif.Params.Mode != "remote" {
		t.Errorf("Expected mode 'remote', got %s", notif.Params.Mode)
	}
	if len(notif.Params.Commands) != 2 || notif.Params.Commands[0] != "BD_ALLOW_REMOTE_MIGRATE=1 bd migrate schema" {
		t.Errorf("Expected remote migration commands, got %v", notif.Params.Commands)
	}
	if notif.Params.Pending != 4 {
		t.Errorf("Expected pending to be 4, got %d", notif.Params.Pending)
	}
}

func TestCommentsFlagInjection(t *testing.T) {
	stubDir := t.TempDir()
	argsFile := filepath.Join(stubDir, "bd-args.txt")
	stubPath := filepath.Join(stubDir, "bd")
	stubScript := fmt.Sprintf("#!/bin/sh\nprintf '%%s\\n' \"$@\" > %q\necho '[{\"id\":\"c1\"}]'\n", argsFile)
	if err := os.WriteFile(stubPath, []byte(stubScript), 0755); err != nil {
		t.Fatalf("os.WriteFile(%q) failed: %v", stubPath, err)
	}

	t.Setenv("PATH", stubDir+string(os.PathListSeparator)+os.Getenv("PATH"))

	var buf bytes.Buffer
	outputWriter = &buf

	ctx := t.Context()
	req := Request{
		Method: "get_comments",
		Params: json.RawMessage(`{"id": "--force"}`),
		ID:     123,
	}

	dispatchRequest(ctx, nil, req)

	var resp Response
	if err := json.Unmarshal(buf.Bytes(), &resp); err != nil {
		t.Fatalf("dispatchRequest(get_comments) invalid JSON: %v (output: %q)", err, buf.String())
	}

	if resp.ID != 123 {
		t.Errorf("dispatchRequest(get_comments) ID = %d, want 123", resp.ID)
	}
	if resp.Error != nil {
		t.Fatalf("dispatchRequest(get_comments) unexpected error: %+v", resp.Error)
	}

	gotBytes, err := os.ReadFile(argsFile)
	if err != nil {
		t.Fatalf("os.ReadFile(%q) failed: %v", argsFile, err)
	}
	gotArgs := strings.Split(strings.TrimSpace(string(gotBytes)), "\n")
	wantArgs := []string{"comments", "--json", "--", "--force"}
	if len(gotArgs) != len(wantArgs) {
		t.Fatalf("handleGetComments invoked bd with args %q, want %q", gotArgs, wantArgs)
	}
	for i := range wantArgs {
		if gotArgs[i] != wantArgs[i] {
			t.Errorf("handleGetComments arg[%d] = %q, want %q (all args: %q)", i, gotArgs[i], wantArgs[i], gotArgs)
		}
	}
}

func TestCheckHealthCaching(t *testing.T) {
	// 1. Create a temporary directory
	tempDir, err := os.MkdirTemp("", "beads-test-")
	if err != nil {
		t.Fatalf("failed to create temp dir: %v", err)
	}
	defer func() { _ = os.RemoveAll(tempDir) }()

	// Create .beads subdirectory
	beadsDir := filepath.Join(tempDir, ".beads")
	if err := os.Mkdir(beadsDir, 0755); err != nil {
		t.Fatalf("failed to create .beads dir: %v", err)
	}

	// Create a dummy issues.jsonl
	jsonlPath := filepath.Join(beadsDir, "issues.jsonl")
	if err := os.WriteFile(jsonlPath, []byte(""), 0644); err != nil {
		t.Fatalf("failed to write dummy issues.jsonl: %v", err)
	}

	// Create a dummy config.yaml so FindBeadsDir recognizes it as a valid project
	configPath := filepath.Join(beadsDir, "config.yaml")
	if err := os.WriteFile(configPath, []byte("issue-prefix: \"watcher\""), 0644); err != nil {
		t.Fatalf("failed to write dummy config.yaml: %v", err)
	}

	// 2. Save original CWD and change to tempDir
	originalWd, err := os.Getwd()
	if err != nil {
		t.Fatalf("failed to get wd: %v", err)
	}
	defer func() {
		_ = os.Chdir(originalWd)
	}()

	if err := os.Chdir(tempDir); err != nil {
		t.Fatalf("failed to chdir: %v", err)
	}

	// 3. Setup mock storage & mock response captures
	var buf bytes.Buffer
	outputWriter = &buf

	// We'll track how many times SearchIssues is called
	searchCallCount := 0
	mockIssues := []*beads.Issue{
		{
			ID:        "issue-1",
			Title:     "Test Issue",
			Status:    "open",
			Priority:  1,
			IssueType: "task",
		},
	}

	storage := &mockStorage{
		mockSearchIssues: func(ctx context.Context, query string, filter beads.IssueFilter) ([]*beads.Issue, error) {
			searchCallCount++
			return mockIssues, nil
		},
	}

	ctx := t.Context()

	// Clear/invalidate the cache before starting
	healthCacheMu.Lock()
	healthCacheValid = false
	healthCacheTime = time.Time{}
	healthCacheMu.Unlock()

	// 4. First call: Cache is invalid, should call SearchIssues (searchCallCount = 1)
	handleCheckHealth(ctx, storage, 1)

	var resp1 Response
	if err := json.Unmarshal(buf.Bytes(), &resp1); err != nil {
		t.Fatalf("failed to unmarshal resp1: %v", err)
	}
	if searchCallCount != 1 {
		t.Errorf("handleCheckHealth(ctx, storage, 1) searchCallCount = %d, want 1", searchCallCount)
	}

	buf.Reset()

	// 5. Second call: Cache should be valid, should NOT call SearchIssues (searchCallCount stays 1)
	handleCheckHealth(ctx, storage, 2)

	var resp2 Response
	if err := json.Unmarshal(buf.Bytes(), &resp2); err != nil {
		t.Fatalf("failed to unmarshal resp2: %v", err)
	}
	if searchCallCount != 1 {
		t.Errorf("handleCheckHealth(ctx, storage, 2) searchCallCount = %d, want 1 (cached)", searchCallCount)
	}

	buf.Reset()

	// 6. Modify the dummy issues.jsonl (update its mod time)
	// On some filesystems/OS, modification time resolution is coarse.
	// We should update the mod time to at least 10 seconds in the future
	futureTime := time.Now().Add(10 * time.Second)
	if err := os.Chtimes(jsonlPath, futureTime, futureTime); err != nil {
		t.Fatalf("failed to change mod time: %v", err)
	}

	// 7. Third call: Cache should detect change, call SearchIssues again (searchCallCount = 2)
	handleCheckHealth(ctx, storage, 3)

	var resp3 Response
	if err := json.Unmarshal(buf.Bytes(), &resp3); err != nil {
		t.Fatalf("failed to unmarshal resp3: %v", err)
	}
	if searchCallCount != 2 {
		t.Errorf("handleCheckHealth(ctx, storage, 3) searchCallCount = %d, want 2 (cache bypassed)", searchCallCount)
	}
}
