//go:build !linux

package main

import "fmt"

func killPreviousDaemon() {}
func writePIDFile()       {}
func daemonize(port int) error {
	return fmt.Errorf("--daemon is only supported on Linux/Android")
}
