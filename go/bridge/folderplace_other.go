//go:build !darwin

package bridge

import "errors"

// handleResolution is false here: the walk alone resolves a path.
const handleResolution = false

// resolveByHandle has no answer here.
var resolveByHandle = func(string) (string, error) {
	return "", errors.New("no handle resolution on this system")
}
