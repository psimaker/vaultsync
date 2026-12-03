// Connection status, events, and configuration queries.
package bridge

import (
	"encoding/json"
	"fmt"
	"strings"
	"time"

	"github.com/syncthing/syncthing/lib/config"
	"github.com/syncthing/syncthing/lib/events"
	"github.com/syncthing/syncthing/lib/model"
)

// EventInfo is a simplified event for the bridge.
type EventInfo struct {
	ID       int                    `json:"id"`
	Type     string                 `json:"type"`
	Time     string                 `json:"time"`
	Relevant bool                   `json:"relevant"`
	Data     map[string]interface{} `json:"data"`
}

type folderErrorDetail struct {
	Reason  string `json:"reason"`
	Message string `json:"message"`
	Path    string `json:"path,omitempty"`
	Changed string `json:"changed"`
}

// Persistent buffered subscription, created in StartSyncthing.
var stEventSub events.BufferedSubscription

var (
	stFolderErrSub      events.BufferedSubscription
	stFolderErrLastID   int
	stFolderErrByFolder = map[string]folderErrorDetail{}
)

const maxBridgeEventsPerPoll = 120

// GetConnectionsJSON returns a JSON array of all device connections with status.
func GetConnectionsJSON() string {
	mu.Lock()
	defer mu.Unlock()

	if !engineUpLocked() || stCfg == nil {
		return "[]"
	}

	devices := stCfg.Devices()
	conns := make([]DeviceInfo, 0, len(devices))
	for _, dev := range devices {
		if dev.DeviceID == stMyID {
			continue
		}
		connected := false
		if stApp != nil && stApp.Internals != nil {
			connected = stApp.Internals.IsConnectedTo(dev.DeviceID)
		}
		conns = append(conns, DeviceInfo{
			DeviceID:  dev.DeviceID.String(),
			Name:      dev.Name,
			Connected: connected,
			Paused:    dev.Paused,
		})
	}
	sortDeviceInfos(conns)

	data, err := json.Marshal(conns)
	if err != nil {
		return "[]"
	}
	return string(data)
}

// GetEventsSince returns a JSON array of events since the given event ID.
// Pass 0 to get all buffered events.
// Blocks up to 500ms waiting for new events — this is intentional to reduce
// busy-polling from the Swift side while keeping latency acceptable for UI updates.
func GetEventsSince(lastID int) string {
	mu.Lock()
	sub := stEventSub
	mu.Unlock()

	if sub == nil {
		return "[]"
	}

	evts := sub.Since(lastID, nil, 500*time.Millisecond)
	if len(evts) == 0 {
		return "[]"
	}
	if len(evts) > maxBridgeEventsPerPoll {
		evts = evts[len(evts)-maxBridgeEventsPerPoll:]
	}

	infos := make([]EventInfo, 0, len(evts))
	for _, ev := range evts {
		infos = append(infos, makeEventInfo(ev))
	}

	data, err := json.Marshal(infos)
	if err != nil {
		return "[]"
	}
	return string(data)
}

func makeEventInfo(ev events.Event) EventInfo {
	return EventInfo{
		// BufferedSubscription.Since consumes the per-subscription cursor.
		// Exporting GlobalID here made Swift feed a different ID domain back
		// into Since, which could skip fresh events after engine startup.
		ID:   ev.SubscriptionID,
		Type: ev.Type.String(),
		// Preserve sub-second ordering. A diagnostics baseline can be taken in
		// the same wall-clock second as a later ItemFinished event; truncating
		// here would make the stronger freshness gate ambiguous.
		Time:     ev.Time.Format(time.RFC3339Nano),
		Relevant: isUserVisibleEventType(ev.Type),
		Data:     bridgeEventData(ev),
	}
}

// GetConfigJSON returns the current Syncthing configuration as JSON.
func GetConfigJSON() string {
	mu.Lock()
	defer mu.Unlock()

	if !engineUpLocked() || stCfg == nil {
		return "{}"
	}

	cfg := stCfg.RawCopy()
	data, err := json.Marshal(cfg)
	if err != nil {
		return "{}"
	}
	return string(data)
}

// SetDiscoveryEnabled toggles local and global discovery.
// Returns empty string on success, error message on failure.
func SetDiscoveryEnabled(local bool, global bool) string {
	mu.Lock()
	defer mu.Unlock()

	if !engineUpLocked() || stCfg == nil {
		return "syncthing not running"
	}

	if err := commitConfigLocked(func(cfg *config.Configuration) {
		cfg.Options.LocalAnnEnabled = local
		cfg.Options.GlobalAnnEnabled = global
	}); err != nil {
		return fmt.Sprintf("modify config: %v", err)
	}

	return ""
}

func asMap(v interface{}) map[string]interface{} {
	if m, ok := v.(map[string]interface{}); ok {
		return m
	}
	data, err := json.Marshal(v)
	if err != nil {
		return nil
	}
	var m map[string]interface{}
	if err := json.Unmarshal(data, &m); err != nil {
		return nil
	}
	return m
}

func isUserVisibleEventType(eventType events.EventType) bool {
	switch eventType {
	case events.StateChanged, events.ItemFinished, events.DeviceConnected, events.DeviceDisconnected, events.FolderErrors:
		return true
	default:
		return false
	}
}

func bridgeEventData(ev events.Event) map[string]interface{} {
	data := asMap(ev.Data)
	if data == nil {
		return map[string]interface{}{}
	}

	out := map[string]interface{}{}

	switch ev.Type {
	case events.StateChanged:
		setStringField(out, "folder", data["folder"])
		setStringField(out, "from", data["from"])
		setStringField(out, "to", data["to"])
		if errMsg, ok := stringFromAny(data["error"]); ok && strings.TrimSpace(errMsg) != "" {
			out["error"] = errMsg
		}
	case events.ItemFinished:
		setStringField(out, "folder", data["folder"])
		setStringField(out, "item", data["item"])
		setStringField(out, "type", data["type"])
		setStringField(out, "action", data["action"])
		if errMsg, ok := stringFromAny(data["error"]); ok && strings.TrimSpace(errMsg) != "" {
			out["error"] = errMsg
		}
	case events.DeviceConnected:
		setStringField(out, "id", data["id"])
		setStringField(out, "deviceName", data["deviceName"])
		setStringField(out, "addr", data["addr"])
	case events.DeviceDisconnected:
		setStringField(out, "id", data["id"])
		if errMsg, ok := stringFromAny(data["error"]); ok && strings.TrimSpace(errMsg) != "" {
			out["error"] = errMsg
		}
	case events.FolderErrors:
		setStringField(out, "folder", data["folder"])
		entries := parseFolderErrorEntries(data["errors"])
		if len(entries) > 0 {
			first := entries[0]
			if first.Error != "" {
				out["message"] = first.Error
				out["reason"] = classifyFolderErrorReason(first.Error)
			}
			if first.Path != "" {
				out["path"] = first.Path
			}
		}
	}

	return out
}

func setStringField(out map[string]interface{}, key string, raw interface{}) {
	if val, ok := stringFromAny(raw); ok {
		out[key] = val
	}
}

func stringFromAny(raw interface{}) (string, bool) {
	switch v := raw.(type) {
	case nil:
		return "", false
	case string:
		return v, true
	case fmt.Stringer:
		return v.String(), true
	case bool:
		if v {
			return "true", true
		}
		return "false", true
	case float64:
		return fmt.Sprintf("%v", v), true
	case float32:
		return fmt.Sprintf("%v", v), true
	case int:
		return fmt.Sprintf("%d", v), true
	case int8:
		return fmt.Sprintf("%d", v), true
	case int16:
		return fmt.Sprintf("%d", v), true
	case int32:
		return fmt.Sprintf("%d", v), true
	case int64:
		return fmt.Sprintf("%d", v), true
	case uint:
		return fmt.Sprintf("%d", v), true
	case uint8:
		return fmt.Sprintf("%d", v), true
	case uint16:
		return fmt.Sprintf("%d", v), true
	case uint32:
		return fmt.Sprintf("%d", v), true
	case uint64:
		return fmt.Sprintf("%d", v), true
	default:
		return "", false
	}
}

func getFolderErrorDetail(folderID string) (folderErrorDetail, bool) {
	mu.Lock()
	defer mu.Unlock()

	if !engineUpLocked() {
		return folderErrorDetail{}, false
	}
	refreshFolderErrorCacheLocked()
	detail, ok := stFolderErrByFolder[folderID]
	return detail, ok
}

func clearFolderErrorDetail(folderID string) {
	mu.Lock()
	defer mu.Unlock()
	delete(stFolderErrByFolder, folderID)
}

func refreshFolderErrorCacheLocked() {
	if stEventSub == nil {
		stFolderErrSub = nil
		stFolderErrLastID = 0
		stFolderErrByFolder = map[string]folderErrorDetail{}
		return
	}

	if stFolderErrSub == nil || stFolderErrSub != stEventSub {
		stFolderErrSub = stEventSub
		stFolderErrLastID = 0
		stFolderErrByFolder = map[string]folderErrorDetail{}
	}

	evts := stEventSub.Since(stFolderErrLastID, nil, 0)
	if len(evts) == 0 {
		return
	}

	for _, ev := range evts {
		if ev.SubscriptionID > stFolderErrLastID {
			stFolderErrLastID = ev.SubscriptionID
		}
		if ev.Type != events.FolderErrors {
			continue
		}

		folderID, detail, ok := folderErrorFromEvent(ev)
		if !ok {
			continue
		}
		stFolderErrByFolder[folderID] = detail
	}
}

func folderErrorFromEvent(ev events.Event) (string, folderErrorDetail, bool) {
	data := asMap(ev.Data)
	if data == nil {
		return "", folderErrorDetail{}, false
	}

	folderID, ok := data["folder"].(string)
	if !ok || folderID == "" {
		return "", folderErrorDetail{}, false
	}

	entries := parseFolderErrorEntries(data["errors"])
	if len(entries) == 0 {
		return "", folderErrorDetail{}, false
	}

	first := entries[0]
	if first.Error == "" {
		return "", folderErrorDetail{}, false
	}

	return folderID, folderErrorDetail{
		Reason:  classifyFolderErrorReason(first.Error),
		Message: first.Error,
		Path:    first.Path,
		Changed: ev.Time.Format("2006-01-02T15:04:05Z07:00"),
	}, true
}

type folderErrorEntry struct {
	Path  string `json:"path"`
	Error string `json:"error"`
}

func parseFolderErrorEntries(raw interface{}) []folderErrorEntry {
	if raw == nil {
		return nil
	}

	data, err := json.Marshal(raw)
	if err != nil {
		return nil
	}

	var entries []folderErrorEntry
	if err := json.Unmarshal(data, &entries); err != nil {
		return nil
	}
	return entries
}

func classifyFolderErrorReason(message string) string {
	msg := strings.ToLower(message)
	switch {
	// The engine's own text for a folder whose index ID cannot be read, so
	// that its changes have no name (fork patch 008, decision 087). The
	// folder's health check asks for the name before CheckPath, so this
	// text never carries a refusal of the directory, and no other reason's
	// words may claim it.
	case strings.Contains(msg, strings.ToLower(model.ErrNoVersionName.Error())):
		return "folder_index_unreadable"
	// The engine's refusals of a folder's directory by its record (#329,
	// decision 084), before the words a read error inside them may carry. A
	// read that failed is no finding about the directory and has a reason of
	// its own.
	case strings.Contains(msg, folderNotItsDirectory):
		return "folder_not_its_directory"
	case strings.Contains(msg, folderDirectoryUnchecked):
		return "folder_directory_unchecked"
	case strings.Contains(msg, "permission denied"),
		strings.Contains(msg, "operation not permitted"),
		strings.Contains(msg, "access denied"):
		return "permission_denied"
	case strings.Contains(msg, "no such file"),
		strings.Contains(msg, "does not exist"),
		strings.Contains(msg, "not found"):
		return "folder_path_missing"
	case strings.Contains(msg, "not a directory"),
		strings.Contains(msg, "invalid path"):
		return "folder_path_invalid"
	case strings.Contains(msg, "no space left"):
		return "disk_full"
	case strings.Contains(msg, "connection refused"),
		strings.Contains(msg, "timeout"),
		strings.Contains(msg, "unreachable"),
		strings.Contains(msg, "network"):
		return "network_error"
	default:
		return "unknown_error"
	}
}
