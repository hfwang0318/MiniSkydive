package main

import (
	"strings"
	"testing"
)

func TestPsSingleQuotePreservesWindowsBackslashesAndEscapesQuotes(t *testing.T) {
	in := `C:\Users\O'Connor$Dev\AppData\Local\Programs\MiniSkydive\MiniSkydive.exe`
	got := psSingleQuote(in)
	want := `'C:\Users\O''Connor$Dev\AppData\Local\Programs\MiniSkydive\MiniSkydive.exe'`
	if got != want {
		t.Fatalf("psSingleQuote(%s) = %s, want %s", in, got, want)
	}
	if strings.Contains(got, `\\`) {
		t.Fatalf("unexpected doubled backslashes in PowerShell single-quoted path: %s", got)
	}
}
