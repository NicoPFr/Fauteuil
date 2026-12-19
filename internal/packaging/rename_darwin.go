//go:build cgo

package packaging

/*
#include <stdio.h>
#include <stdlib.h>
*/
import "C"

import (
	"os"
	"unsafe"
)

func renameBundle(source, destination string, replace bool) error {
	src, dst := C.CString(source), C.CString(destination)
	defer C.free(unsafe.Pointer(src))
	defer C.free(unsafe.Pointer(dst))
	flags := C.uint(C.RENAME_EXCL)
	if replace {
		flags = C.RENAME_SWAP
	}
	if result, err := C.renamex_np(src, dst, flags); result != 0 {
		return &os.LinkError{Op: "renamex_np", Old: source, New: destination, Err: err}
	}
	return nil
}
