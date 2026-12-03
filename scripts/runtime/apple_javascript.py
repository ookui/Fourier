"""The eval/call subset used by Fourier's pinned AkShare price decoders on macOS."""

import ctypes as C
import json
import weakref

_js = C.CDLL("/System/Library/Frameworks/JavaScriptCore.framework/JavaScriptCore")
ptr = C.c_void_p
error_pointer = C.POINTER(ptr)


def _bind(name, result, *args):
    function = getattr(_js, name)
    function.argtypes = list(args)
    function.restype = result
    return function


_create = _bind("JSGlobalContextCreate", ptr, ptr)
_release = _bind("JSGlobalContextRelease", None, ptr)
_string = _bind("JSStringCreateWithUTF8CString", ptr, C.c_char_p)
_drop = _bind("JSStringRelease", None, ptr)
_eval = _bind("JSEvaluateScript", ptr, ptr, ptr, ptr, ptr, C.c_int, error_pointer)
_to_json = _bind("JSValueCreateJSONString", ptr, ptr, ptr, C.c_uint, error_pointer)
_to_string = _bind("JSValueToStringCopy", ptr, ptr, ptr, error_pointer)
_length = _bind("JSStringGetMaximumUTF8CStringSize", C.c_size_t, ptr)
_copy = _bind("JSStringGetUTF8CString", C.c_size_t, ptr, ptr, C.c_size_t)


def _read(owned_string):
    if not owned_string:
        return None
    try:
        buffer = C.create_string_buffer(_length(owned_string))
        count = _copy(owned_string, buffer, len(buffer))
        return buffer.raw[: max(0, count - 1)].decode()
    finally:
        _drop(owned_string)


class MiniRacer:
    def __init__(self):
        self.context = _create(None)
        self._cleanup = weakref.finalize(self, _release, self.context)

    def eval(self, script):
        error = ptr()
        value = _string(script.encode())
        try:
            result = _eval(self.context, value, None, None, 1, C.byref(error))
            if error:
                raise ValueError(_read(_to_string(self.context, error, None)))
            serialized = _read(_to_json(self.context, result, 0, C.byref(error)))
            if error:
                raise ValueError(_read(_to_string(self.context, error, None)))
            return json.loads(serialized) if serialized else None
        finally:
            _drop(value)

    def call(self, method, *args):
        return self.eval(
            f"globalThis[{json.dumps(method)}](...{json.dumps(args, allow_nan=False)})"
        )
