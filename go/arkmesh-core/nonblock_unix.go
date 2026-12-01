//go:build !windows

package main

import "syscall"

func setNonblock(fd int) error {
	return syscall.SetNonblock(fd, true)
}
