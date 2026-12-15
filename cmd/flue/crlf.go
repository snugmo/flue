package main

import "io"

// crlfWriter terminates bare newlines as \r\n, for log output written
// to a terminal while a child (a podman exec requesting a tty) owns it
// in raw mode — raw mode disables ONLCR, so a bare \n would leave the
// cursor mid-row and the next record would start where the previous
// ended. \r\n renders correctly in raw mode and is a no-op at column
// zero in cooked mode; a \n already preceded by \r passes through
// unchanged.
type crlfWriter struct {
	w      io.Writer
	lastCR bool // the last byte written to w was a '\r'
}

func (c *crlfWriter) Write(p []byte) (int, error) {
	var out []byte
	for _, b := range p {
		if b == '\n' && !c.lastCR {
			out = append(out, '\r')
		}
		out = append(out, b)
		c.lastCR = b == '\r'
	}
	if len(out) == 0 {
		return 0, nil
	}
	if _, err := c.w.Write(out); err != nil {
		return 0, err
	}
	// The consumer (slog) reads only the error; report the input
	// consumed, not the \r-augmented bytes written.
	return len(p), nil
}
