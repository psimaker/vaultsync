package tray

import (
	"strings"
	"testing"
	"unicode/utf8"
)

// #291, the review of part 2: on Linux nothing holds the rest of a shortened
// text, a text of any length is bounded before it is broken, a wide character
// takes two columns, and a Hangul syllable written as its letters is one
// character.

// lineColumns is how many columns line takes.
func lineColumns(line string) int { return span(clusters(line), columns) }

// A Mac shows a shortened text's whole in each line's tooltip; a Linux panel
// gets no tooltip over D-Bus, so there a text is shown whole up to
// MenuLinesWhole lines, and only a longer one is shortened.
func TestIssue291_OnLinuxALongTextIsShownWhole(t *testing.T) {
	if MenuLinesOn("darwin") != MenuLinesMost || MenuLinesOn("linux") != MenuLinesWhole || MenuLinesWhole <= MenuLinesMost {
		t.Fatalf("darwin %d, linux %d", MenuLinesOn("darwin"), MenuLinesOn("linux"))
	}
	for name, text := range map[string]string{
		"start, no answer yet":               startNoAnswerYet,
		"start's refusal for an older build": startOlderRefusal,
		"a dialog that failed, at its bound": dialogFailureAtMost,
		"a note after a start that worked":   "✓ VaultSync is running again.\nNote: this VaultSync is older than the one set up on this computer: its sync engine is Syncthing 2.1.8, this vaultsync brings 2.1.7. Run the setup link to get the current VaultSync.",
	} {
		lines := MenuLines(text, MenuLinesOn("linux"))
		if len(MenuLines(text, MenuLinesOn("darwin"))) != MenuLinesMost {
			t.Errorf("%s: not shortened on a Mac", name)
		}
		var words []string
		for _, l := range lines {
			if l.Tooltip != "" || lineColumns(l.Text) > MenuLineWidth {
				t.Errorf("%s: %+v", name, l)
			}
			words = append(words, strings.Fields(l.Text)...)
		}
		if want := strings.Fields(strings.Join(paragraphs(text), " ")); strings.Join(words, " ") != strings.Join(want, " ") {
			t.Errorf("%s: not whole on Linux:\n%q", name, texts(lines))
		}
	}
	// Past the bound, shortened as on a Mac: its first lines, its end.
	long := strings.Repeat("This sentence says nothing new. ", 30) + "Run vaultsync status in a terminal."
	lines := texts(MenuLines(long, MenuLinesWhole))
	if len(lines) != MenuLinesWhole || !strings.HasPrefix(lines[0], "This sentence says nothing new.") || !strings.HasSuffix(lines[0], cutMark) || lines[len(lines)-1] != "Run vaultsync status in a terminal." {
		t.Errorf("past the bound:\n%q", lines)
	}
}

// A text from the local agent can be of any length; it is bounded before it
// is broken into lines, so that the menu's loop is not held by it. Without
// the bound, 220,000 characters of sentences took more than a minute, one
// letter with 200,000 marks 21 seconds.
func TestIssue291_ALongTextIsBoundedBeforeItIsBroken(t *testing.T) {
	// Twice the bound: long enough that it must be cut, short enough that
	// the test ends quickly without the bound too.
	sentences := strings.Repeat("Word here. ", 2*menuTextMost/len("Word here. ")+1)
	marks := "a" + strings.Repeat("\u0301", 2*menuTextMost)
	for name, text := range map[string]string{"sentences": sentences, "marks on one letter": marks, "one word": strings.Repeat("x", 2*menuTextMost)} {
		for _, most := range []int{MenuLinesMost, MenuLinesWhole} {
			lines := MenuLines(text, most)
			if len(lines) == 0 || len(lines) > most {
				t.Fatalf("%s, %d lines: %d", name, most, len(lines))
			}
			// What the lines keep of the text: the tooltip where they are
			// shortened, else the lines themselves.
			kept := lines[0].Tooltip
			if kept == "" {
				kept = strings.Join(texts(lines), "")
			}
			if n := utf8.RuneCountInString(kept); n > menuTextMost+1 || !strings.Contains(kept, cutMark) {
				t.Errorf("%s, %d lines: %d letters and marks kept", name, most, n)
			}
		}
		if n := utf8.RuneCountInString(notificationText(text)); n > menuTextMost+1 {
			t.Errorf("%s: a notification of %d letters and marks", name, n)
		}
	}
	// What is kept is the text's beginning and its end, the middle gone; the
	// end begins with a character of its own, not with marks whose letter
	// was cut off. Here the cut falls among the ten marks on b.
	tail := strings.Repeat("c", menuTextMost/2-5)
	got := bounded([]string{strings.Repeat("a", menuTextMost) + "b" + strings.Repeat("\u0301", 10) + tail})
	if len(got) != 1 || got[0] != strings.Repeat("a", menuTextMost/2)+cutMark+tail {
		t.Errorf("%q", got)
	}
}

// A CJK ideograph, kana, a Hangul syllable, a fullwidth form and most emoji
// take two columns of a line; a line holds at most MenuLineWidth columns, so
// a notice that names a vault in Chinese does not widen the menu again. The
// characters the menu's own texts hold — a dash, an arrow, a quote mark, the
// ellipsis — take one.
func TestIssue291_AWideCharacterTakesTwoColumns(t *testing.T) {
	for _, c := range []string{"—", "→", "“", "”", "…", "✓", "é", "x", "Ä"} {
		if columns(c) != 1 {
			t.Errorf("%q takes %d columns", c, columns(c))
		}
	}
	for _, c := range []string{"笔", "の", "ノ", "한", "ㄱ", "Ａ", "。", "\U0001F600", "\U0001F1E9\U0001F1EA", "\U00020000"} {
		if columns(c) != 2 {
			t.Errorf("%q takes %d columns", c, columns(c))
		}
	}
	for name, text := range map[string]string{
		"a Chinese word":  strings.Repeat("笔记本", 40),
		"Japanese":        "Could not open " + strings.Repeat("東京のノート", 12) + " here.",
		"Korean":          "Every vault on your Hub already syncs here: " + strings.Repeat("한국어 노트 ", 15),
		"fullwidth forms": strings.Repeat("ＶａｕｌｔＳｙｎｃ", 10),
	} {
		for _, l := range MenuLines(text, MenuLinesWhole) {
			if n := lineColumns(l.Text); n > MenuLineWidth {
				t.Errorf("%s: %d columns: %q", name, n, l.Text)
			}
		}
	}
	// Thirty ideographs fill a line.
	lines := texts(MenuLines(strings.Repeat("笔", 100), MenuLinesWhole))
	if len(lines) != 4 || utf8.RuneCountInString(lines[0]) != 30 || utf8.RuneCountInString(lines[3]) != 10 {
		t.Errorf("%q", lines)
	}
	// A shortened line keeps its mark within the width.
	short := texts(MenuLines(strings.Repeat("笔", 400), MenuLinesMost))
	if last := short[len(short)-1]; !strings.HasSuffix(last, cutMark) || lineColumns(last) > MenuLineWidth {
		t.Errorf("%q", short)
	}
}

// decomposed is s with each Hangul syllable written as its letters, as a
// Mac's file names hold Korean: a leading consonant, a vowel and maybe a
// final consonant.
func decomposed(s string) string {
	var b strings.Builder
	for _, r := range s {
		if r < 0xAC00 || r > 0xD7A3 {
			b.WriteRune(r)
			continue
		}
		i := r - 0xAC00
		b.WriteRune(0x1100 + i/(21*28))
		b.WriteRune(0x1161 + i%(21*28)/28)
		if t := i % 28; t != 0 {
			b.WriteRune(0x11A7 + t)
		}
	}
	return b.String()
}

// A Hangul syllable written as its letters is one character: a line is broken
// where it is broken for the same syllable written as one, never between a
// consonant and its vowel.
func TestIssue291_AHangulSyllableWrittenAsItsLettersIsOneCharacter(t *testing.T) {
	if got := decomposed("한"); got != "\u1112\u1161\u11ab" {
		t.Fatalf("decomposed: %q", got)
	}
	for _, s := range []string{"\u1112\u1161\u11ab", "\u1100\u1161", "\u1100\ud7b0\ud7cb"} {
		if c := clusters(s); len(c) != 1 || columns(c[0]) != 2 {
			t.Errorf("%q: %q", s, c)
		}
	}
	for name, text := range map[string]string{
		"a path":        "Could not open /Users/me/" + strings.Repeat("한국어노트폴더/", 8) + "메모 here.",
		"a long word":   strings.Repeat("한글", 70),
		"a long notice": strings.Repeat("이 볼트는 이미 이 컴퓨터에서 동기화됩니다. ", 12) + "vaultsync status 를 실행하세요.",
	} {
		for _, most := range []int{MenuLinesMost, MenuLinesWhole} {
			composed, letters := texts(MenuLines(text, most)), texts(MenuLines(decomposed(text), most))
			if len(composed) != len(letters) {
				t.Fatalf("%s, %d: %d lines against %d", name, most, len(composed), len(letters))
			}
			for i := range composed {
				if decomposed(composed[i]) != letters[i] {
					t.Errorf("%s, %d: line %d: %q, as letters %q", name, most, i, composed[i], letters[i])
				}
			}
		}
	}
	got := notificationText(decomposed(strings.Repeat("한", 2*notifyMost)))
	if c := clusters(got); len(c) != notifyMost || c[len(c)-2] != decomposed("한") {
		t.Errorf("a notification ends on %q", c[len(c)-2:])
	}
}
