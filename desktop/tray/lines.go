package tray

import (
	"strings"
	"unicode"
	"unicode/utf8"
)

// The menu's longer texts: a notice, and the line under the headline. A menu
// item is one line however long its text; macOS cuts a long one in its
// middle, where a remedy often stands, and widens the whole menu for it
// (#291). Such a text is shown on a few short lines instead, and a
// notification carries it whole.

const (
	// MenuLineWidth is how many columns a line of the menu holds; a wide
	// character takes two (columns).
	MenuLineWidth = 60
	// MenuLinesMost is how many lines a notice, or the line under the
	// headline, takes at most on a Mac, where each line's tooltip holds the
	// whole text of a shortened one.
	MenuLinesMost = 4
	// MenuLinesWhole is how many it takes at most on Linux, where nothing
	// else holds the rest: the menu reaches the panel over D-Bus, whose menu
	// items carry no tooltip. A text is shown whole up to it.
	MenuLinesWhole = 12
	// notifyMost bounds a notification's text, in characters: every text
	// the menu says fits, and one from outside (an agent's refusal) is cut.
	notifyMost = 400
	// menuTextMost bounds a text, in letters and marks, before it is broken
	// into lines (bounded).
	menuTextMost = 4000
	// cutMark ends a line after which something was left out.
	cutMark = "…"
)

// MenuLinesOn is how many lines a notice, or the line under the headline,
// takes at most on goos.
func MenuLinesOn(goos string) int {
	if goos == "darwin" {
		return MenuLinesMost
	}
	return MenuLinesWhole
}

// MenuLines is text as the menu shows it, on at most most lines.
//
// Each paragraph is cleaned as any text from outside (oneLine). It is broken
// at its spaces into lines of at most MenuLineWidth columns; a word longer
// than a line, such as a path, is broken where it must, never inside a
// character (clusters).
//
// Where more was said than most lines hold, the middle goes: the first lines,
// the last of them ending in "…", and the longest end of the text that fits
// in the lines left. That end starts at a sentence or clause: after ". ",
// "; ", " — " or ": ", or at a paragraph. A text that says its cause and then
// its remedy keeps its remedy that way. Then every line's tooltip holds the
// whole text, which only a Mac shows (MenuLinesMost, MenuLinesWhole).
func MenuLines(text string, most int) []Line {
	pars := bounded(paragraphs(text))
	var lines []string
	for _, p := range pars {
		lines = append(lines, breakLine(p, MenuLineWidth)...)
	}
	if len(lines) <= most {
		return asLines(lines, "")
	}
	return asLines(shortened(pars, most), strings.Join(pars, "\n"))
}

// bounded is pars with at most menuTextMost letters and marks in all: a
// longer text keeps its first and its last half, "…" between them. Every text
// the menu says is far shorter. The bound keeps a longer one, which only the
// local agent could send, from holding the menu's loop: shortened breaks the
// rest of a text into lines once for each sentence in it, and clusters grows
// a character a mark at a time — more than a minute for 220,000 characters
// of sentences, 21 seconds for one letter with 200,000 marks. It counts
// letters and marks, not characters, so that the marks on one letter count.
func bounded(pars []string) []string {
	r := []rune(strings.Join(pars, "\n"))
	if len(r) <= menuTextMost {
		return pars
	}
	head, tail := r[:menuTextMost/2], r[len(r)-menuTextMost/2:]
	// The end begins with a character of its own, not with the marks of one
	// that was cut off.
	for len(tail) > 0 && joinsPrevious(tail[0]) {
		tail = tail[1:]
	}
	return paragraphs(string(head) + cutMark + string(tail))
}

// notificationText is text for a notification, which leaves this app for the
// system's notification service: on one line, cleaned as any text from
// outside, at most notifyMost characters.
func notificationText(text string) string {
	s := strings.Join(bounded(paragraphs(text)), " ")
	c := clusters(s)
	if len(c) <= notifyMost {
		return s
	}
	return marked(c[:notifyMost], notifyMost, one)
}

// paragraphs is text's paragraphs, each cleaned (oneLine), the empty ones left
// out.
func paragraphs(text string) []string {
	var pars []string
	for _, p := range strings.Split(text, "\n") {
		if p = oneLine(p); p != "" {
			pars = append(pars, p)
		}
	}
	return pars
}

func asLines(lines []string, tooltip string) []Line {
	out := make([]Line, len(lines))
	for i, l := range lines {
		out[i] = Line{Text: l, Tooltip: tooltip}
	}
	return out
}

// tailMarks are where the end of a text may begin: after the end of a
// sentence or a clause.
var tailMarks = []string{". ", "; ", " — ", ": "}

// shortened is pars on most lines: the first lines and the longest end that
// fits in the lines left, at least one line before it. Without such an end,
// the first most lines.
func shortened(pars []string, most int) []string {
	for k, p := range pars {
		// The start of this paragraph, then each mark in it, from the first:
		// the first end that fits is the longest.
		starts := []int{}
		if k > 0 {
			starts = append(starts, 0)
		}
		for i := 0; i < len(p); {
			at, mark := nextMark(p[i:])
			if at < 0 {
				break
			}
			starts = append(starts, i+at+len(mark))
			i += at + len(mark)
		}
		for _, s := range starts {
			tail := append([]string{strings.TrimSpace(p[s:])}, pars[k+1:]...)
			var tailLines []string
			for _, t := range tail {
				tailLines = append(tailLines, breakLine(t, MenuLineWidth)...)
			}
			if len(tailLines) == 0 || len(tailLines) > most-1 {
				continue
			}
			head := append(append([]string{}, pars[:k]...), strings.TrimSpace(p[:s]))
			var headLines []string
			for _, h := range head {
				headLines = append(headLines, breakLine(h, MenuLineWidth)...)
			}
			keep := most - len(tailLines)
			if len(headLines) == 0 {
				continue
			}
			if len(headLines) > keep {
				headLines = headLines[:keep]
			}
			headLines[len(headLines)-1] = marked(clusters(headLines[len(headLines)-1]), MenuLineWidth, columns)
			return append(headLines, tailLines...)
		}
	}
	var lines []string
	for _, p := range pars {
		lines = append(lines, breakLine(p, MenuLineWidth)...)
	}
	lines = lines[:most]
	lines[most-1] = marked(clusters(lines[most-1]), MenuLineWidth, columns)
	return lines
}

// nextMark finds the first of tailMarks in s: where, and which.
func nextMark(s string) (int, string) {
	at, which := -1, ""
	for _, m := range tailMarks {
		if i := strings.Index(s, m); i >= 0 && (at < 0 || i < at) {
			at, which = i, m
		}
	}
	return at, which
}

// marked is the line c with cutMark at its end, within width as size counts
// its characters: what does not fit goes, at a space where there is one.
func marked(c []string, width int, size func(string) int) string {
	if span(c, size)+1 > width {
		c = c[:fitting(c, width-1, size)]
		for i := len(c) - 1; i > 0; i-- {
			if c[i] == " " {
				c = c[:i]
				break
			}
		}
	}
	return strings.TrimRight(strings.Join(c, ""), " ") + cutMark
}

// breakLine breaks s at its spaces into lines of at most width columns. A
// word longer than a line is broken where it must, between two characters.
func breakLine(s string, width int) []string {
	var lines []string
	var line []string
	used := 0
	for _, word := range strings.Split(s, " ") {
		if word == "" {
			continue
		}
		w := clusters(word)
		need := span(w, columns)
		if used > 0 {
			need++
		}
		if used+need <= width {
			if used > 0 {
				line = append(line, " ")
			}
			line = append(line, w...)
			used += need
			continue
		}
		if used > 0 {
			lines = append(lines, strings.Join(line, ""))
			line, used = nil, 0
		}
		for span(w, columns) > width {
			n := max(fitting(w, width, columns), 1)
			lines = append(lines, strings.Join(w[:n], ""))
			w = w[n:]
		}
		line, used = w, span(w, columns)
	}
	if len(line) > 0 {
		lines = append(lines, strings.Join(line, ""))
	}
	return lines
}

// columns is how many columns a character (clusters) takes on a line: two
// for a wide one, one for any other.
func columns(c string) int {
	if r, _ := utf8.DecodeRuneInString(c); wide(r) {
		return 2
	}
	return 1
}

// one counts every character as one, as a notification's bound does.
func one(string) int { return 1 }

// span is how much c takes, as size counts each character.
func span(c []string, size func(string) int) int {
	n := 0
	for _, x := range c {
		n += size(x)
	}
	return n
}

// fitting is how many of c's first characters fit in room, as size counts
// them.
func fitting(c []string, room int, size func(string) int) int {
	used := 0
	for i, x := range c {
		if used += size(x); used > room {
			return i
		}
	}
	return len(c)
}

// wideRanges are the blocks whose characters take two columns: Hangul
// leading consonants and syllables, CJK ideographs, symbols and punctuation,
// kana, Bopomofo, Yi, fullwidth forms, regional indicators (two make a flag
// of two columns) and the blocks of most emoji. Counting an emoji that is
// drawn narrow as two only makes its line shorter.
var wideRanges = [][2]rune{
	{0x1100, 0x115F},   // Hangul Jamo, leading consonants
	{0x2E80, 0x303E},   // CJK radicals, Kangxi, CJK symbols and punctuation
	{0x3041, 0x33FF},   // kana, Bopomofo, Hangul compatibility jamo, enclosed and compatibility CJK
	{0x3400, 0x4DBF},   // CJK extension A
	{0x4E00, 0x9FFF},   // CJK unified ideographs
	{0xA000, 0xA4CF},   // Yi
	{0xA960, 0xA97F},   // Hangul Jamo extended A, leading consonants
	{0xAC00, 0xD7A3},   // Hangul syllables
	{0xF900, 0xFAFF},   // CJK compatibility ideographs
	{0xFE10, 0xFE19},   // vertical forms
	{0xFE30, 0xFE6F},   // CJK compatibility forms, small form variants
	{0xFF00, 0xFF60},   // fullwidth forms
	{0xFFE0, 0xFFE6},   // fullwidth signs
	{0x1F1E6, 0x1F1FF}, // regional indicators
	{0x1F300, 0x1F64F}, // pictographs, emoticons
	{0x1F680, 0x1F6FF}, // transport and map symbols
	{0x1F900, 0x1F9FF}, // supplemental symbols and pictographs
	{0x20000, 0x3FFFD}, // CJK extensions B and later
}

func wide(r rune) bool {
	for _, w := range wideRanges {
		if r >= w[0] && r <= w[1] {
			return true
		}
	}
	return false
}

// clusters splits s into what reads as one character, so that no line is
// broken inside one: a letter with the marks that combine with it, an emoji
// with its variation selector or skin tone, two regional indicators that make
// a flag, and what a zero-width joiner joins. Text the menu shows has lost
// its joiners and tags already (oneLine); the rule keeps them all the same.
func clusters(s string) []string {
	var out []string
	var prev rune
	lone := false // the last cluster is one regional indicator alone
	for _, r := range s {
		switch {
		case len(out) == 0:
		case joinsPrevious(r), prev == 0x200D:
			out[len(out)-1] += string(r)
			prev = r
			continue
		case regional(r) && lone:
			out[len(out)-1] += string(r)
			prev, lone = r, false
			continue
		}
		out = append(out, string(r))
		prev, lone = r, regional(r)
	}
	return out
}

// joinsPrevious reports a character that belongs to the one before it: a
// combining or spacing mark (variation selectors among them), a conjoining
// Hangul vowel or final consonant (a syllable written as its letters, as a
// Mac's file names hold Korean), an emoji's skin tone, a zero-width joiner,
// an emoji tag.
func joinsPrevious(r rune) bool {
	return unicode.In(r, unicode.Mn, unicode.Me, unicode.Mc) ||
		(r >= 0x1160 && r <= 0x11FF) || (r >= 0xD7B0 && r <= 0xD7FF) ||
		(r >= 0x1F3FB && r <= 0x1F3FF) || r == 0x200D || (r >= 0xE0020 && r <= 0xE007F)
}

// regional reports a regional indicator: two make a flag.
func regional(r rune) bool { return r >= 0x1F1E6 && r <= 0x1F1FF }
