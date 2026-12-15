// Checks the page the server sends (shell.html in served mode) in a real WebView.
//
// A bare WebKit.WebView loads the /doc address of an in-process Server, so the page has no window.webkit message
// handler, as in a browser. The test drives the page with script and reads the comments files it writes. The cache
// directory is a temp one, so comments and serve.json stay out of the real cache.
//
// It builds a WebView, so it needs a display and skips (exit 77) without one.

private delegate bool Cond ();

private int failures = 0;
private Mdex.Server server;
private WebKit.WebView view;
private string dir;

private void check (string name, bool ok) {
    print ("%s %s\n", ok ? "ok  " : "FAIL", name);
    if (!ok) {
        failures++;
    }
}

private void spit (string path, string text) {
    try {
        FileUtils.set_contents (path, text);
    } catch (GLib.FileError e) {
        error ("cannot write %s: %s", path, e.message);
    }
}

private async void wait_ms (uint ms) {
    GLib.Timeout.add (ms, () => {
        wait_ms.callback ();
        return GLib.Source.REMOVE;
    });
    yield;
}

/** The page's answer to a script that returns a string. */
private async string ask (string js) {
    try {
        var result = yield view.call_async_javascript_function (js, -1, null, null, null, null);
        return result.to_string ();
    } catch (GLib.Error e) {
        return "error: %s".printf (e.message);
    }
}

/** Waits up to five seconds for a JavaScript expression to hold in the page. */
private async bool page_has (string expression) {
    for (int i = 0; i < 100; i++) {
        if ((yield ask ("return String(Boolean(%s));".printf (expression))) == "true") {
            return true;
        }
        yield wait_ms (50);
    }
    return false;
}

/** Waits up to five seconds for something outside the page, such as a comments file, to hold. */
private async bool until (Cond cond) {
    for (int i = 0; i < 100; i++) {
        if (cond ()) {
            return true;
        }
        yield wait_ms (50);
    }
    return false;
}

/** Loads a document and waits for the page to show its title, so the previous page does not pass for the new one. */
private async bool open_doc (string path, string title) {
    view.load_uri ("http://127.0.0.1:%u/doc?path=%s&token=%s".printf (server.port, Uri.escape_string (path, null, false), server.token));
    return yield page_has ("document.querySelector('#output h1')?.textContent === '%s'".printf (title));
}

private void remove_tree (string path) {
    if (FileUtils.test (path, FileTest.IS_DIR)) {
        try {
            var tree = Dir.open (path);
            string? name;
            while ((name = tree.read_name ()) != null) {
                remove_tree (Path.build_filename (path, name));
            }
        } catch (GLib.FileError e) {
            // Already gone.
        }
    }
    FileUtils.remove (path);
}

/** What a session does: writes a reply on the first comment. */
private void session_replies (string path, string reply) {
    try {
        string text;
        FileUtils.get_contents (path, out text);
        var parser = new Json.Parser ();
        parser.load_from_data (text);
        parser.get_root ().get_array ().get_object_element (0).set_string_member ("reply", reply);
        var generator = new Json.Generator ();
        generator.set_root (parser.get_root ());
        spit (path, generator.to_data (null));
    } catch (GLib.Error e) {
        error ("session write failed: %s", e.message);
    }
}

private const string PRESS_C = "document.dispatchEvent(new KeyboardEvent('keydown', { key: 'c', bubbles: true }));";
private const string ASK_SHOWN = "!document.getElementById('mdex-ask').hidden";
private const string PANEL_SHOWN = "!document.getElementById('mdex-panel').hidden";

/** Presses Enter or Escape in the first input of a selector. */
private string key_in (string selector, string key) {
    return "document.querySelector('%s').dispatchEvent(new KeyboardEvent('keydown', { key: '%s', bubbles: true }));".printf (selector, key);
}

private string click_button (string label) {
    return "[...document.querySelectorAll('#mdex-panel button')].find(b => b.textContent === '%s').click();".printf (label);
}

private async void check_document (string doc) {
    var comments = new Mdex.Comments (Mdex.Comments.path_for (doc));
    comments.add ("text to comment", "Say <b>more</b>");
    session_replies (Mdex.Comments.path_for (doc), "Added <i>it</i>");

    check ("the served page renders the document with no WebKit handler", yield open_doc (doc, "Title"));
    check ("the document's comment is underlined", yield page_has ("document.querySelector('#output mark.mdex-comment')?.dataset.id === 'c1'"));
    // The test browser cannot ask for dark, so the check also looks for a script that would follow the browser's scheme.
    check ("the page stays light whatever the browser's scheme",
        yield page_has ("document.documentElement.dataset.theme === 'light' && ![...document.scripts].some(s => s.textContent.includes('matchMedia(\"(prefers-color-scheme'))"));
    // github-markdown.css puts its dark colours on .markdown-body when the browser is dark; this rule stands in for it.
    yield ask ("document.styleSheets[0].insertRule('.markdown-body { --bgColor-default: #0d1117; --fgColor-default: #f0f6fc; }', document.styleSheets[0].cssRules.length); return '';");
    check ("the forced light theme beats the GitHub dark colours on the document",
        yield page_has ("getComputedStyle(document.querySelector('.markdown-body')).backgroundColor === 'rgb(255, 255, 255)'"));
    yield ask ("document.styleSheets[0].deleteRule(document.styleSheets[0].cssRules.length - 1); return '';");

    // A link opens in a new tab if it is a web or mail link, and is no link otherwise, so the shell is never replaced.
    string links = yield ask ("return JSON.stringify([...document.querySelectorAll('#output a')].map(a => [a.getAttribute('href'), a.target, a.rel]));");
    check ("web links open in a new tab and others are not links",
        links == "[[\"https://example.com/x\",\"_blank\",\"noopener noreferrer\"],[null,\"\",\"\"],[null,\"\",\"\"],[null,\"\",\"\"]]");

    check ("the comments list starts closed", yield page_has ("document.getElementById('mdex-panel')?.hidden === true"));
    yield ask ("document.getElementById('mdex-toggle').click(); return '';");
    check ("the toggle button opens the list", yield page_has (PANEL_SHOWN));
    string shown = yield ask ("return document.getElementById('mdex-panel').textContent;");
    // A comment is text; markup in it must not become elements.
    check ("a comment and its reply are shown as text", shown.contains ("Say <b>more</b>") && shown.contains ("Added <i>it</i>"));
    check ("comment text makes no elements", (yield ask ("return String(document.getElementById('mdex-panel') !== null && document.querySelector('#mdex-panel b, #mdex-panel i, #mdex-panel img') === null);")) == "true");
    check ("an answered comment has no Edit button", (yield ask ("return String([...document.querySelectorAll('#mdex-panel button')].map(b => b.textContent));")) == "Resolve,Dismiss");

    // A click on the underline selects the comment in the list.
    yield ask ("document.getElementById('mdex-toggle').click(); return '';");
    check ("the toggle button closes the list", yield page_has ("document.getElementById('mdex-panel').hidden"));
    yield ask ("document.querySelector('#output mark.mdex-comment').click(); return '';");
    check ("a click on a marked passage opens the list at that comment",
        yield page_has (PANEL_SHOWN + " && document.activeElement.dataset.id === 'c1'"));

    // A reply a session writes later shows without a reload.
    new Mdex.Comments (Mdex.Comments.path_for (doc)).add ("Title", "Heading note");
    check ("a comment written to the file appears without a reload", yield page_has ("document.getElementById('mdex-panel').textContent.includes('Heading note')"));
    check ("and is underlined", yield page_has ("document.querySelectorAll('#output mark.mdex-comment').length >= 2"));

    yield ask (click_button ("Resolve"));
    check ("Resolve writes the status", yield until (() => comments.load ().size > 0 && comments.load ()[0].status == "resolved"));
    check ("a resolved comment moves into the closed group and loses its underline",
        yield page_has ("document.querySelector('#mdex-panel details .mdex-item[data-id=\"c1\"]') && !document.querySelector('#output mark[data-id=\"c1\"]')"));
}

private async void check_commenting (string fresh) {
    var file = new Mdex.Comments (Mdex.Comments.path_for (fresh));
    check ("a second document renders in the same page", yield open_doc (fresh, "Fresh"));

    yield ask ("window.mdex.reveal('this passage', 1);" + PRESS_C + "return '';");
    check ("pressing C on a selection shows a text box", yield page_has (ASK_SHOWN));
    yield ask (key_in ("#mdex-ask input", "Escape"));
    bool closed = yield page_has ("document.getElementById('mdex-ask').hidden");
    check ("Escape closes the box and saves nothing", closed && file.load ().is_empty);

    yield ask ("window.mdex.reveal('this passage', 1);" + PRESS_C + "return '';");
    yield page_has (ASK_SHOWN);
    yield ask (key_in ("#mdex-ask input", "Enter"));
    bool kept = yield page_has (ASK_SHOWN);
    check ("Enter on an empty box saves nothing and keeps the box", kept && file.load ().is_empty);
    yield ask ("document.querySelector('#mdex-ask input').value = 'Looks good'; " + key_in ("#mdex-ask input", "Enter") + " return '';");
    check ("Enter saves the comment to the comments file",
        yield until (() => { var all = file.load (); return all.size == 1 && all[0].quote == "this passage" && all[0].body == "Looks good" && all[0].occurrence == 1; }));
    check ("the first comment opens the list with the comment in it",
        yield page_has (PANEL_SHOWN + " && document.querySelector('#mdex-panel .mdex-item')?.textContent.includes('Looks good')"));
    check ("the box closes and the passage is underlined",
        yield page_has ("document.getElementById('mdex-ask').hidden && document.querySelector('#output mark.mdex-comment')"));

    yield ask (click_button ("Edit"));
    yield ask ("document.querySelector('#mdex-panel .mdex-item input').value = 'Looks great'; " + key_in ("#mdex-panel .mdex-item input", "Enter") + " return '';");
    check ("Edit rewrites the body of an unanswered comment", yield until (() => file.load ().size > 0 && file.load ()[0].body == "Looks great"));
    check ("and the list shows it", yield page_has ("document.querySelector('#mdex-panel .mdex-item')?.textContent.includes('Looks great')"));

    // The list is open now, and the box for the next comment must stay above it.
    yield ask ("window.mdex.reveal('please', 1);" + PRESS_C + "return '';");
    yield page_has (ASK_SHOWN);
    check ("the comment box is above the open list",
        (yield ask ("const box = document.getElementById('mdex-ask'); const r = box.getBoundingClientRect(); return String(box.contains(document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2)));")) == "true");
    yield ask (key_in ("#mdex-ask input", "Escape"));

    // The quote is gone from the document, so the list says so.
    spit (fresh, "# Fresh\n\nAnother passage now.\n");
    check ("a document change shows without a reload", yield page_has ("document.querySelector('#output')?.textContent.includes('Another passage now')"));
    check ("an open comment whose text is gone says so", yield page_has ("document.getElementById('mdex-panel').textContent.includes('Text changed')"));
}

private async void check_scroll (string long_doc) {
    var file = new Mdex.Comments (Mdex.Comments.path_for (long_doc));
    file.add ("final marker passage", "Down here");
    check ("a long document renders", yield open_doc (long_doc, "Long"));
    yield ask ("document.getElementById('mdex-toggle').click(); document.querySelector('#mdex-panel .mdex-item').click(); return '';");
    check ("clicking a comment scrolls to its passage", yield page_has ("window.scrollY > 200"));

    // A change keeps the reader where they are, also when the document itself is rendered again.
    yield ask ("window.before = window.scrollY; return '';");
    string text;
    try {
        FileUtils.get_contents (long_doc, out text);
    } catch (GLib.FileError e) {
        error ("cannot read %s: %s", long_doc, e.message);
    }
    spit (long_doc, text + "\nExtra at the end.\n");
    check ("a document change shows without a reload", yield page_has ("document.getElementById('output').textContent.includes('Extra at the end')"));
    check ("and keeps the scroll position", (yield ask ("return String(Math.abs(window.scrollY - window.before) < 2);")) == "true");
    file.add ("Row 2 of", "Up here");
    check ("a new comment shows in the list", yield page_has ("document.getElementById('mdex-panel').textContent.includes('Up here')"));
    check ("and keeps the scroll position too", (yield ask ("return String(Math.abs(window.scrollY - window.before) < 2);")) == "true");
}

private async void check_navigation (string meta, string how) {
    check ("a document with a meta refresh renders%s".printf (how), yield open_doc (meta, "Meta"));
    string shell_uri = view.get_uri ();
    yield wait_ms (1500);
    check ("a meta refresh does not replace the shell%s".printf (how), view.get_uri () == shell_uri && (yield ask ("return document.querySelector('#output h1')?.textContent ?? 'none';")) == "Meta");

    // A reload from the browser is not a navigation of the page's making, so the page does not stop it.
    yield ask ("window.marker = 1; return '';");
    view.reload ();
    check ("a reload shows the document again%s".printf (how),
        yield page_has ("window.marker === undefined && document.querySelector('#output h1')?.textContent === 'Meta'"));
}

/** Runs script at the start of every page the view loads from now on, before the page's own scripts. */
private void inject (string script) {
    view.get_user_content_manager ().add_script (new WebKit.UserScript (script, WebKit.UserContentInjectedFrames.ALL_FRAMES, WebKit.UserScriptInjectionTime.START, null, null));
}

// The server a document's image points at: it records what each request says about where it came from.
private Soup.Server spy;
private string[] requests;

private bool spied (string path) {
    foreach (string request in requests) {
        if (request.has_prefix (path + " ")) {
            return true;
        }
    }
    return false;
}

private async void check_referrer (string with_attribute, string with_meta) {
    spy = new Soup.Server ("server-header", "spy");
    spy.add_handler (null, (s, msg, p, query) => {
        requests += "%s %s".printf (p, msg.get_request_headers ().get_one ("Referer") ?? "");
        msg.set_status (404, null);
    });
    try {
        spy.listen_local (0, Soup.ServerListenOptions.IPV4_ONLY);
    } catch (GLib.Error e) {
        error ("cannot start the spy server: %s", e.message);
    }
    uint port = spy.get_uris ().data.get_port ();
    spit (with_attribute, "# Ref\n\n<img referrerpolicy=\"unsafe-url\" src=\"http://127.0.0.1:%u/attribute.png\">\n\n<div style=\"background:url(http://127.0.0.1:%u/style.png)\">styled</div>\n".printf (port, port));
    spit (with_meta, "# RefMeta\n\n<meta name=\"referrer\" content=\"unsafe-url\">\n\n<img src=\"http://127.0.0.1:%u/meta.png\">\n".printf (port));

    check ("a document with an image that sets its own referrer policy renders", yield open_doc (with_attribute, "Ref"));
    check ("the image is still fetched", yield until (() => spied ("/attribute.png")));
    check ("a document with a meta referrer policy renders", yield open_doc (with_meta, "RefMeta"));
    check ("the image after it is still fetched", yield until (() => spied ("/meta.png")));
    yield wait_ms (300);
    bool leaked = false;
    foreach (string request in requests) {
        leaked = leaked || request.contains ("token=");
    }
    check ("no request to another host carries the token in its Referer", !leaked);
    // style-src has no 'unsafe-inline', but a style attribute that arrives through a template is not checked against it.
    check ("a style attribute in the document loads nothing", !spied ("/style.png"));
    spy.disconnect ();
}

// A click on a link with a ping address makes the browser send the page's address, token included, in Ping-From.
private async void check_ping (string with_ping) {
    spit (with_ping, "# Ping\n\n<a href=\"https://example.com/p\" ping=\"https://example.com/ping\">go</a>\n");
    check ("a document with a link that pings renders", yield open_doc (with_ping, "Ping"));
    check ("the link keeps no ping address", (yield ask ("return String(document.querySelector('#output a').hasAttribute('ping'));")) == "false");
}

private async void check_catch_up (string flaky) {
    spit (flaky, "# Flaky\n\nBefore.\n");
    check ("a document renders", yield open_doc (flaky, "Flaky"));
    // The page's next fetch of the document fails once, as a network error does.
    yield ask ("window.failNextDoc = 1; return '';");
    spit (flaky, "# Flaky\n\nAfter the failure.\n");
    check ("a fetch that failed was made", yield page_has ("window.failedDocs === 1"));
    check ("the page catches up after a failed load without another change", yield page_has ("document.getElementById('output').textContent.includes('After the failure')"));
}

private async void check_coverage (string ticket) {
    check ("a ticket renders", yield open_doc (ticket, "Ticket"));
    check ("a ticket with a plan shows its coverage", yield page_has ("document.querySelector('#output mark.mdex-covered')"));
}

private async void check_export_menu (string path) {
    check ("a document with bold text renders", yield open_doc (path, "Menu"));
    check ("the page has an export menu button", yield page_has ("document.getElementById('mdex-menu')"));
    check ("the menu is closed at first", yield page_has ("document.getElementById('mdex-menu-list')?.hidden === true"));
    yield ask ("document.getElementById('mdex-menu').click(); return '';");
    check ("the button opens the menu", yield page_has ("document.getElementById('mdex-menu-list').hidden === false"));
    check ("the menu lists one item per exporter, Slack message included",
        yield page_has ("document.querySelectorAll('#mdex-menu-list [role=menuitem]').length === JSON.parse(window.mdex.list()).length && [...document.querySelectorAll('#mdex-menu-list button')].some(b => b.textContent === 'Slack message')"));

    // No real clipboard in the test: the stub keeps the plain text of whatever is written.
    yield ask ("window.copied = null; window.copiedHtml = null; Object.defineProperty(navigator, 'clipboard', { value: { writeText: t => { window.copied = t; return Promise.resolve(); }, write: items => Promise.all([items[0].getType('text/plain'), items[0].getType('text/html')]).then(bs => Promise.all(bs.map(b => b.text()))).then(([t, html]) => { window.copied = t; window.copiedHtml = html; }) }, configurable: true }); return '';");
    yield ask ("[...document.querySelectorAll('#mdex-menu-list button')].find(b => b.textContent === 'Slack message').click(); return '';");
    check ("choosing Slack message copies the document as Slack text", yield page_has ("window.copied?.includes('*bold*') && !window.copied.includes('**')"));
    check ("the Slack copy carries HTML too", yield page_has ("window.copiedHtml?.includes('<b>bold</b>') || window.copiedHtml?.includes('<strong>bold</strong>')"));
    check ("the menu closes and a status shows", yield page_has ("document.getElementById('mdex-menu-list').hidden && document.getElementById('mdex-status').textContent.includes('Slack message')"));
    // A phone's own bars can cover the bottom of the page, so the status shows under the menu button.
    check ("the status shows under the menu button", yield page_has ("document.getElementById('mdex-status').getBoundingClientRect().top >= document.getElementById('mdex-menu').getBoundingClientRect().bottom && document.getElementById('mdex-status').getBoundingClientRect().top < 120"));
    check ("opening the menu hides the status, which would cover its first item",
        (yield ask ("document.getElementById('mdex-menu').click(); return String(document.getElementById('mdex-status').hidden);")) == "true");
    yield ask ("document.getElementById('mdex-menu').click(); return '';");

    // A browser with writeText but no rich clipboard still gets the plain text.
    yield ask ("window.copied = null; navigator.clipboard.write = undefined; document.getElementById('mdex-menu').click(); [...document.querySelectorAll('#mdex-menu-list button')].find(b => b.textContent === 'Slack message').click(); return '';");
    check ("without a rich clipboard the plain text is copied", yield page_has ("window.copied?.includes('*bold*')"));

    // An exporter that throws still closes the menu and says so.
    yield ask ("window.realRun = mdex.run; mdex.run = () => { throw new Error('boom'); }; document.getElementById('mdex-menu').click(); [...document.querySelectorAll('#mdex-menu-list button')].find(b => b.textContent === 'Slack message').click(); return '';");
    check ("a failing export closes the menu and reports it", yield page_has ("document.getElementById('mdex-menu-list').hidden && document.getElementById('mdex-status').textContent === 'Copy failed'"));

    // Last, because it takes navigator.clipboard and document.execCommand away for the rest of the page.
    // Safari on a plain-http address has no navigator.clipboard. The test browser runs no real copy, so the stub
    // sends the copy event the browser would send and keeps what the page puts in it.
    yield ask ("mdex.run = window.realRun; window.copied = null; window.copiedHtml = null; Object.defineProperty(navigator, 'clipboard', { value: undefined, configurable: true }); document.execCommand = cmd => { const data = new DataTransfer(); document.dispatchEvent(new ClipboardEvent(cmd, { clipboardData: data, cancelable: true })); window.copied = data.getData('text/plain'); window.copiedHtml = data.getData('text/html'); return true; }; const menu = document.getElementById('mdex-menu'); menu.focus(); menu.click(); [...document.querySelectorAll('#mdex-menu-list button')].find(b => b.textContent === 'Slack message').click(); return '';");
    check ("without navigator.clipboard the Slack text is copied", yield page_has ("window.copied?.includes('*bold*')"));
    check ("without navigator.clipboard the copy carries HTML too", yield page_has ("window.copiedHtml?.includes('<b>bold</b>') || window.copiedHtml?.includes('<strong>bold</strong>')"));
    check ("without navigator.clipboard a status shows", yield page_has ("document.getElementById('mdex-status').textContent.includes('Slack message')"));
    check ("without navigator.clipboard focus goes back where it was", yield page_has ("document.activeElement?.id === 'mdex-menu'"));
}

private async void run () {
    string doc = Path.build_filename (dir, "doc.md");
    string fresh = Path.build_filename (dir, "fresh.md");
    string meta = Path.build_filename (dir, "meta.md");
    string ticket = Path.build_filename (dir, "x.ticket.md");
    string long_doc = Path.build_filename (dir, "long.md");
    var rows = new StringBuilder ("# Long\n\n");
    for (int i = 1; i <= 60; i++) {
        rows.append_printf ("Row %d of the long page.\n\n", i);
    }
    spit (long_doc, rows.str + "The final marker passage.\n");
    spit (doc, "# Title\n\nSome text to comment on.\n\nA [web link](https://example.com/x), a [local one](other.md), a [script](javascript:alert(1)) and a [mail](mailto:a@b?attach=/etc/passwd).\n");
    spit (fresh, "# Fresh\n\nPick this passage please.\n");
    spit (meta, "# Meta\n\n<meta http-equiv=\"refresh\" content=\"0;url=about:blank\">\n");
    spit (ticket, "# Ticket\n\nThe ticket wants a button.\n");
    spit (Path.build_filename (dir, "x.md"), "# Plan\n\n## Criteria\n1. A button, <q>wants a button</q>.\n");

    yield check_document (doc);
    yield check_commenting (fresh);
    yield check_scroll (long_doc);
    yield check_catch_up (Path.build_filename (dir, "flaky.md"));
    yield check_referrer (Path.build_filename (dir, "ref.md"), Path.build_filename (dir, "refmeta.md"));
    yield check_ping (Path.build_filename (dir, "ping.md"));
    yield check_coverage (ticket);
    string menu = Path.build_filename (dir, "menu.md");
    spit (menu, "# Menu\n\nSome **bold** words.\n");
    yield check_export_menu (menu);
    yield check_navigation (meta, "");
    // A browser without the Navigation API has only the page's own handling of the document to stop a meta refresh.
    inject ("Object.defineProperty(window, 'navigation', { value: undefined, configurable: true });");
    bool opened = yield open_doc (doc, "Title");
    check ("the Navigation API is gone for the rest", opened && (yield ask ("return typeof window.navigation;")) == "undefined");
    yield check_navigation (meta, " without the Navigation API");
}

public static int main (string[] args) {
    if (!Gtk.init_check ()) {
        print ("skip: no display\n");
        return 77;
    }
    try {
        dir = DirUtils.make_tmp ("mdex-serverpage-XXXXXX");
    } catch (GLib.FileError e) {
        error ("no temp dir: %s", e.message);
    }
    // Before the first call that reads the cache directory, which GLib then remembers.
    Environment.set_variable ("XDG_CACHE_HOME", Path.build_filename (dir, "cache"), true);

    server = new Mdex.Server ();
    try {
        server.start ();
    } catch (GLib.Error e) {
        error ("cannot start the server: %s", e.message);
    }

    var loop = new GLib.MainLoop ();
    view = new WebKit.WebView ();
    // For check_catch_up: a page fetch of the document that fails when the test says so, and counts how often it did.
    inject ("const real = window.fetch; window.failNextDoc = 0; window.failedDocs = 0; window.fetch = function (resource, init) { if (String(resource).startsWith('/api/doc') && window.failNextDoc > 0) { window.failNextDoc--; window.failedDocs++; return Promise.reject(new TypeError('injected failure')); } return real.call(window, resource, init); };");
    // Selections and layout need a shown view.
    var window = new Gtk.Window ();
    window.set_default_size (500, 700);
    window.child = view;
    window.present ();
    run.begin ((obj, res) => {
        run.end (res);
        loop.quit ();
    });
    loop.run ();

    remove_tree (dir);
    print ("%s\n", failures == 0 ? "all passed" : "%d failed".printf (failures));
    return failures == 0 ? 0 : 1;
}
