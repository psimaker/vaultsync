package tray

import (
	"context"
	"errors"
	"reflect"
	"strings"
	"testing"
	"time"
)

func onPath(names ...string) func(string) (string, error) {
	return func(n string) (string, error) {
		for _, h := range names {
			if h == n {
				return "/usr/bin/" + n, nil
			}
		}
		return "", errors.New("not found")
	}
}

// #291: a notification's body holds text from outside, such as a Hub's name
// and its refusal. A Linux notification server may draw it as markup, and
// whether it lists "body-markup" does not say whether it does: dunst 1.12.2
// without a "markup" line lists none and draws a raw body's tags. So "&", "<"
// and ">" always go as entities, an entity already written too, which then
// shows as typed. The title is this app's own. A Mac shows the text as it is.
func TestIssue291_ALinuxNotificationsBodyIsAlwaysEscaped(t *testing.T) {
	for text, want := range map[string]string{
		`The Hub "<b>Home</b>" refused: <a href="https://example.com">pair again</a> <img src="x">`: `The Hub "&lt;b&gt;Home&lt;/b&gt;" refused: &lt;a href="https://example.com"&gt;pair again&lt;/a&gt; &lt;img src="x"&gt;`,
		"The vault R&D syncs.":            "The vault R&amp;D syncs.",
		"Written as &lt;b&gt; and &amp;.": "Written as &amp;lt;b&amp;gt; and &amp;amp;.",
		"Paused":                          "Paused",
	} {
		name, args, _, ok := notifyCommand("linux", onPath("notify-send"), text)
		if !ok || name != "notify-send" || !reflect.DeepEqual(args, []string{"--", "VaultSync", want}) {
			t.Errorf("linux, %q: %s %q", text, name, args)
		}
		name, _, stdin, ok := notifyCommand("darwin", onPath(), text)
		if !ok || name != "osascript" || stdin != "display notification "+appleScriptString(text)+` with title "VaultSync"` {
			t.Errorf("mac, %q: %s %q", text, name, stdin)
		}
	}
}

// The menu cuts a notification to notifyMost characters before it is
// escaped: a cut made after would fall inside an entity, here inside the
// "&gt;" of the third of three characters at the cut.
func TestIssue291_ANotificationIsCutBeforeItIsEscaped(t *testing.T) {
	got := make(chan []string, 1)
	c := &Controller{Notify: notifyWith("linux", onPath("notify-send"), func(_ context.Context, _ string, args []string, _ string) (string, string, int, error) {
		got <- args
		return "", "", 0, nil
	})}
	c.notify(context.Background(), strings.Repeat("a", notifyMost-3)+"&<>"+strings.Repeat("b", 100))
	select {
	case args := <-got:
		if want := strings.Repeat("a", notifyMost-3) + "&amp;&lt;…"; args[2] != want {
			t.Errorf("body ends %q", args[2][len(args[2])-20:])
		}
	case <-time.After(5 * time.Second):
		t.Fatal("no notification")
	}
}
