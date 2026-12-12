"""Check the packaged ABI and passive discovery without requiring a phone."""
import ctypes as c
import sys

emit = c.CFUNCTYPE(None, c.c_int, c.c_uint64, c.c_uint64, c.c_int64, c.c_char_p)
request = c.CDLL(sys.argv[1]).fm_usb
request.argtypes = [c.c_int, c.c_uint64, c.c_uint32, c.c_uint32, c.c_char_p, c.c_char_p, c.c_uint32, emit]
request.restype = c.c_int
ignore = emit(lambda *_: None)
for operation in (0, 0, 4):
    if request(operation, 0, 0, 0, None, None, 0, ignore):
        sys.exit("USB discovery failed")
