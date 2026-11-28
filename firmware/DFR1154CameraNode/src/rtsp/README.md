ESP32-RTSPServer 1.3.5 by rjsachse (MIT, see LICENSE), vendored.

Patched: genUtils.cpp extractSessionID() no longer writes into the request buffer. The original cut off all headers after 'Session:', so clients that send Authorization after Session (ffmpeg / PhoneBox) got 401 on PLAY.
