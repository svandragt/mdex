# mdex

A GTK 4 Markdown editor in Vala, with a WebKitGTK preview and a local web server that serves the same preview to a browser. The README describes what users see.

## Build and run

- `make` sets up `build/` with meson and compiles. The binary is `build/src/mdex`.
- `make run` starts the editor.
- `make install` installs to `~/.local`.

## Test

The GTK and WebKit tests open real windows, which take focus from the desktop. Run them on a headless X display:

```sh
Xvfb :98 -screen 0 1280x800x24 -nolisten tcp &
env -u WAYLAND_DISPLAY DISPLAY=:98 GDK_BACKEND=x11 meson test -C build --num-processes 1
kill %1
```

`build/meson-logs/testlog.txt` lists each check, and a failed check starts with `FAIL`.

## Layout

- `src/` holds the Vala code. `src/Server.vala` is the browser server, and `src/Preview.vala` builds the preview page.
- `data/web/shell.html` is the preview page for both the window and the browser. Code that runs only in the browser sits after the check for the WebKit message handler.
- `tests/serverpage.vala` drives the served page in a WebKit view and checks it with JavaScript.

## The browser page

- The server listens on 127.0.0.1 only. `mdex --url <file>.md` prints a page address and starts the server when none is running.
- A server you start from `build/src/mdex` keeps serving that build until you stop it with `pkill -f 'mdex --serve'`.
- Safari gives a page on a plain-http address that is not localhost no `navigator.clipboard`, so the copy menu falls back to `document.execCommand('copy')` there.
