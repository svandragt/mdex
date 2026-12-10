// Checks Server, which lets a browser read and comment on documents.
//
// The server runs in this process on a loopback port and a Soup.Session talks to
// it. The cache directory is a temp one, so the comments and serve.json stay out of the real cache.

private int failures = 0;
private Soup.Session session;
private Mdex.Server server;
private string dir;

private void check (string name, bool ok) {
    if (ok) {
        print ("ok   %s\n", name);
        return;
    }
    failures++;
    print ("FAIL %s\n", name);
}

private void spit (string path, string text) {
    try {
        FileUtils.set_contents (path, text);
    } catch (GLib.FileError e) {
        error ("cannot write %s: %s", path, e.message);
    }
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

private string slurp (string path) {
    string text = "";
    try {
        FileUtils.get_contents (path, out text);
    } catch (GLib.FileError e) {
        // A missing file reads as empty.
        text = "";
    }
    return text;
}

/** What a session does: writes a reply on the first comment, leaving the rest of the file alone. */
private void session_replies (string path, string reply) {
    try {
        var parser = new Json.Parser ();
        parser.load_from_data (slurp (path));
        parser.get_root ().get_array ().get_object_element (0).set_string_member ("reply", reply);
        var generator = new Json.Generator ();
        generator.set_root (parser.get_root ());
        spit (path, generator.to_data (null));
    } catch (GLib.Error e) {
        error ("session write failed: %s", e.message);
    }
}

private string url (string route, string? path, string? token = null) {
    string u = "http://127.0.0.1:%u%s?".printf (server.port, route);
    if (path != null) {
        u += "path=%s&".printf (Uri.escape_string (path, null, false));
    }
    return token != null ? u + "token=" + token : u;
}

/** One request; the status is 0 when none came back. */
private async string fetch (string method, string uri, string? body, out uint status) {
    status = 0;
    var msg = new Soup.Message (method, uri);
    if (body != null) {
        msg.set_request_body_from_bytes ("application/json", new Bytes (body.data));
    }
    try {
        var bytes = yield session.send_and_read_async (msg, Priority.DEFAULT, null);
        status = msg.status_code;
        uint8[] data = Bytes.unref_to_data (bytes);
        data += 0;
        return (string) data;
    } catch (GLib.Error e) {
        warning ("%s %s: %s", method, uri, e.message);
        return "";
    }
}

private Json.Object? parse (string text) {
    try {
        var parser = new Json.Parser ();
        parser.load_from_data (text);
        var root = parser.get_root ();
        return root != null && root.get_node_type () == Json.NodeType.OBJECT ? root.get_object () : null;
    } catch (GLib.Error e) {
        return null;
    }
}

private string comment_json (string path, string quote, string body, int occurrence = 1) {
    var b = new Json.Builder ();
    b.begin_object ();
    b.set_member_name ("path").add_string_value (path);
    b.set_member_name ("quote").add_string_value (quote);
    b.set_member_name ("body").add_string_value (body);
    b.set_member_name ("occurrence").add_int_value (occurrence);
    b.end_object ();
    return Json.to_string (b.get_root (), false);
}

private string member_json (string path, string id, string name, string value) {
    var b = new Json.Builder ();
    b.begin_object ();
    b.set_member_name ("path").add_string_value (path);
    b.set_member_name ("id").add_string_value (id);
    b.set_member_name (name).add_string_value (value);
    b.end_object ();
    return Json.to_string (b.get_root (), false);
}

private async void run () {
    string doc = Path.build_filename (dir, "doc.md");
    string other = Path.build_filename (dir, "other.md");
    string ticket = Path.build_filename (dir, "x.ticket.md");
    string plan = Path.build_filename (dir, "x.md");
    spit (doc, "# Title\n\nSome text to comment on.\n");
    spit (other, "# Other\n\nSeparate document.\n");
    spit (ticket, "# Ticket\n\nThe ticket wants a button.\n");
    spit (plan, "# Plan\n\n## Criteria\n1. A button, <q>wants a button</q>.\n\nNot covered: <q>Ticket</q> - nothing to do.\n");
    string token = server.token;
    uint status;
    string text;

    // Access: no token, a wrong token, and paths that are not regular .md files.
    text = yield fetch ("POST", url ("/api/comment", null), comment_json (doc, "text", "No token"), out status);
    check ("a POST without a token is 403", status == 403);
    text = yield fetch ("POST", url ("/api/comment", null, "wrong"), comment_json (doc, "text", "Wrong token"), out status);
    check ("a POST with a wrong token is 403", status == 403);
    check ("a refused POST writes no comments file", !FileUtils.test (Mdex.Comments.path_for (doc), FileTest.EXISTS));
    text = yield fetch ("GET", url ("/api/doc", doc), null, out status);
    check ("a GET without a token is 403", status == 403);
    text = yield fetch ("GET", url ("/doc", doc), null, out status);
    check ("the page without a token is 403", status == 403);
    string txt = Path.build_filename (dir, "notes.txt");
    spit (txt, "plain");
    text = yield fetch ("GET", url ("/api/doc", txt, token), null, out status);
    check ("a .txt path is 403", status == 403);
    text = yield fetch ("GET", url ("/api/doc", Path.build_filename (dir, "gone.md"), token), null, out status);
    check ("a missing .md path is 403", status == 403);
    DirUtils.create_with_parents (Path.build_filename (dir, "folder.md"), 0700);
    text = yield fetch ("GET", url ("/api/doc", Path.build_filename (dir, "folder.md"), token), null, out status);
    check ("a directory named .md is 403", status == 403);
    text = yield fetch ("GET", url ("/api/doc", "doc.md", token), null, out status);
    check ("a relative path is 403", status == 403);
    text = yield fetch ("POST", url ("/api/comment", null, token), comment_json (txt, "plain", "On a txt"), out status);
    check ("a comment on a .txt path is 403", status == 403);
    text = yield fetch ("GET", url ("/api/ping", null), null, out status);
    check ("ping without a token is 403", status == 403);
    text = yield fetch ("GET", url ("/api/ping", null, token), null, out status);
    check ("ping with the token is 200", status == 200);

    // The page is the shell, with the connection to its own origin allowed.
    text = yield fetch ("GET", url ("/doc", doc, token), null, out status);
    check ("the page is 200 html with the shell in it", status == 200 && text.contains ("window.mdex") && text.contains ("<html"));
    check ("the served page may connect to itself", text.contains ("connect-src 'self'"));
    check ("the served page keeps the script policy", text.contains ("default-src 'none'; connect-src 'self'; script-src 'nonce-"));

    // A comment lands in the file the GTK app and `mdex --comments-path` use.
    text = yield fetch ("POST", url ("/api/comment", null, token), comment_json (doc, "text to comment", "Say more", 2), out status);
    check ("a POST with the token is 200", status == 200);
    var written = new Mdex.Comments (Mdex.Comments.path_for (doc)).load ();
    check ("the comment is read back by Comments.load",
        written.size == 1 && written[0].quote == "text to comment" && written[0].body == "Say more"
        && written[0].occurrence == 2 && written[0].status == "open");
    text = yield fetch ("POST", url ("/api/comment", null, token), comment_json (doc, "text", "  "), out status);
    check ("a blank comment is refused", status == 400 && new Mdex.Comments (Mdex.Comments.path_for (doc)).load ().size == 1);

    // The document, its comments and no coverage for a plain document.
    text = yield fetch ("GET", url ("/api/doc", doc, token), null, out status);
    var reply = parse (text);
    check ("/api/doc is 200 JSON", status == 200 && reply != null);
    if (reply != null) {
        check ("/api/doc holds the document text", reply.get_string_member ("md") == "# Title\n\nSome text to comment on.\n");
        var comments = reply.get_array_member ("comments");
        var first = comments.get_length () == 1 ? comments.get_object_element (0) : null;
        check ("/api/doc holds the comment with what the page needs",
            first != null && first.get_string_member ("id") == "c1" && first.get_string_member ("quote") == "text to comment"
            && first.get_string_member ("original_quote") == "text to comment"
            && first.get_int_member ("occurrence") == 2 && first.get_string_member ("body") == "Say more"
            && first.get_string_member ("status") == "open" && first.get_string_member ("title") == "Say more"
            && first.has_member ("reply") && first.get_null_member ("reply"));
        check ("a document without a plan has null coverage", reply.get_null_member ("coverage"));
    }

    // A reply a session wrote shows up in the comment's title.
    var comments_file = new Mdex.Comments (Mdex.Comments.path_for (doc));
    session_replies (Mdex.Comments.path_for (doc), "Added");
    text = yield fetch ("GET", url ("/api/doc", doc, token), null, out status);
    reply = parse (text);
    check ("a reply is in the comment and its title",
        reply != null && reply.get_array_member ("comments").get_object_element (0).get_string_member ("reply") == "Added"
        && reply.get_array_member ("comments").get_object_element (0).get_string_member ("title") == "Say more\n↳ Added");

    // Edit and status.
    text = yield fetch ("POST", url ("/api/edit", null, token), member_json (doc, "c1", "body", "Changed"), out status);
    check ("an edit after a reply is refused", status == 400 && comments_file.load ()[0].body == "Say more");
    text = yield fetch ("POST", url ("/api/status", null, token), member_json (doc, "c1", "status", "resolved"), out status);
    check ("resolving is 200 and persists", status == 200 && comments_file.load ()[0].status == "resolved");
    text = yield fetch ("POST", url ("/api/status", null, token), member_json (doc, "c1", "status", "bogus"), out status);
    check ("a bogus status is refused", status == 400 && comments_file.load ()[0].status == "resolved");
    text = yield fetch ("POST", url ("/api/status", null, token), member_json (other, "c1", "status", "dismissed"), out status);
    check ("a status for an unknown comment is refused", status == 400);
    text = yield fetch ("POST", url ("/api/comment", null, token), "not json", out status);
    check ("a body that is not JSON is 400", status == 400);
    text = yield fetch ("POST", url ("/api/comment", null, token), null, out status);
    check ("an empty body is 400", status == 400);

    // Two documents from one server keep their own text and comments.
    text = yield fetch ("POST", url ("/api/comment", null, token), comment_json (other, "Separate", "Elsewhere"), out status);
    check ("a comment on a second document is 200", status == 200);
    text = yield fetch ("GET", url ("/api/doc", other, token), null, out status);
    reply = parse (text);
    check ("the second document has its own text and comment",
        reply != null && reply.get_string_member ("md").contains ("Separate document.")
        && reply.get_array_member ("comments").get_length () == 1
        && reply.get_array_member ("comments").get_object_element (0).get_string_member ("body") == "Elsewhere");
    check ("the first document's comments are unchanged", new Mdex.Comments (Mdex.Comments.path_for (doc)).load ().size == 1);
    text = yield fetch ("POST", url ("/api/edit", null, token), member_json (other, "c1", "body", "Edited"), out status);
    check ("an edit of an open, unanswered comment is 200 and persists",
        status == 200 && new Mdex.Comments (Mdex.Comments.path_for (other)).load ()[0].body == "Edited");

    // A ticket carries the coverage of the plan beside it.
    text = yield fetch ("GET", url ("/api/doc", ticket, token), null, out status);
    reply = parse (text);
    var coverage = reply != null && !reply.get_null_member ("coverage") ? reply.get_object_member ("coverage") : null;
    check ("a ticket with a plan has coverage", coverage != null);
    if (coverage != null) {
        var covered = coverage.get_array_member ("covered");
        var item = covered.get_length () == 1 ? covered.get_object_element (0) : null;
        check ("the covered quote has its number, text and the criterion as title",
            item != null && item.get_int_member ("n") == 1 && item.get_string_member ("quote") == "wants a button"
            && item.get_string_member ("title").has_prefix ("A button"));
        var gaps = coverage.get_array_member ("gaps");
        check ("the Not covered line is a gap with its reason",
            gaps.get_length () == 1 && gaps.get_object_element (0).get_string_member ("quote") == "Ticket"
            && gaps.get_object_element (0).get_string_member ("reason") == "nothing to do.");
    }

    // A link is judged by what it points at: a .md name that leads to another file must not serve that file.
    string secret = Path.build_filename (dir, "secret.txt");
    string target = Path.build_filename (dir, "target.md");
    string leak = Path.build_filename (dir, "leak.md");
    string alias = Path.build_filename (dir, "alias.md");
    spit (secret, "private");
    spit (target, "# Target\n");
    Posix.symlink (secret, leak);
    Posix.symlink (target, alias);
    text = yield fetch ("GET", url ("/api/doc", leak, token), null, out status);
    check ("a .md link to a .txt file is 403", status == 403 && !text.contains ("private"));
    text = yield fetch ("GET", url ("/api/version", leak, token), null, out status);
    check ("the version of a .md link to a .txt file is 403", status == 403);
    text = yield fetch ("POST", url ("/api/comment", null, token), comment_json (leak, "private", "Leaks"), out status);
    check ("a comment on a .md link to a .txt file is 403 and writes nothing",
        status == 403 && !FileUtils.test (Mdex.Comments.path_for (leak), FileTest.EXISTS));
    text = yield fetch ("GET", url ("/api/doc", alias, token), null, out status);
    check ("a .md link to a .md file is served", status == 200 && text.contains ("Target"));
    check ("the link keeps its own spelling, which keys its comments", Mdex.Server.doc_path (alias) == alias);

    // A route is its exact path: the server matches handlers by prefix.
    text = yield fetch ("GET", url ("/docx", doc, token), null, out status);
    check ("/docx is 404", status == 404);
    text = yield fetch ("GET", url ("/api/docx", doc, token), null, out status);
    check ("/api/docx is 404", status == 404);

    // The page must not send its address, which holds the token, to another host.
    var page = new Soup.Message ("GET", url ("/doc", doc, token));
    try {
        yield session.send_and_read_async (page, Priority.DEFAULT, null);
    } catch (GLib.Error e) {
        warning ("page: %s", e.message);
    }
    check ("the page is sent with Referrer-Policy: no-referrer", page.get_response_headers ().get_one ("Referrer-Policy") == "no-referrer");
    text = yield fetch ("GET", url ("/doc", doc, token), null, out status);
    check ("the served page asks for no referrer", text.contains ("<meta name=\"referrer\" content=\"no-referrer\">"));
    try {
        check ("the preview's page is as it was", !Mdex.Preview.shell_html ().contains ("name=\"referrer\""));
    } catch (GLib.Error e) {
        check ("the preview's page is as it was: %s".printf (e.message), false);
    }

    // The version changes when the document, its comments file or the plan changes, so a page that polls it knows when to reload.
    text = yield fetch ("GET", url ("/api/version", ticket, token), null, out status);
    check ("the version is 200 with a value", status == 200 && text != "");
    string version = text;
    text = yield fetch ("GET", url ("/api/version", ticket, token), null, out status);
    check ("the version is the same while nothing changes", text == version);
    new Mdex.Comments (Mdex.Comments.path_for (ticket)).add ("Ticket", "Seen by the page");
    text = yield fetch ("GET", url ("/api/version", ticket, token), null, out status);
    check ("writing the comments file changes the version", text != version);
    version = text;
    spit (ticket, "# Ticket\n\nThe ticket wants a button, now.\n");
    text = yield fetch ("GET", url ("/api/version", ticket, token), null, out status);
    check ("writing the document changes the version", text != version);
    version = text;
    spit (plan, "# Plan\n\n## Criteria\n1. A button.\n");
    text = yield fetch ("GET", url ("/api/version", ticket, token), null, out status);
    check ("writing the plan changes the version", text != version);
    string alone = "";
    text = yield fetch ("GET", url ("/api/version", doc, token), null, out status);
    alone = text;
    FileUtils.remove (Mdex.Comments.path_for (doc));
    text = yield fetch ("GET", url ("/api/version", doc, token), null, out status);
    check ("removing the comments file changes the version", status == 200 && text != alone);
    text = yield fetch ("GET", url ("/api/version", txt, token), null, out status);
    check ("the version of a .txt path is 403", status == 403);
    text = yield fetch ("GET", url ("/api/version", ticket), null, out status);
    check ("the version without a token is 403", status == 403);
    text = yield fetch ("POST", url ("/api/version", ticket, token), "{}", out status);
    check ("a POST to the version is 405", status == 405);
}

public static int main (string[] args) {
    try {
        dir = DirUtils.make_tmp ("mdex-server-XXXXXX");
    } catch (GLib.FileError e) {
        error ("no temp dir: %s", e.message);
    }
    // Before the first call that reads the cache directory, which GLib then remembers.
    Environment.set_variable ("XDG_CACHE_HOME", Path.build_filename (dir, "cache"), true);

    // A lock file that a killed server left behind holds no lock, so it must not stop this start.
    DirUtils.create_with_parents (Path.build_filename (dir, "cache", "mdex"), 0700);
    spit (Path.build_filename (dir, "cache", "mdex", "serve.lock"), "");

    session = new Soup.Session ();
    server = new Mdex.Server ();
    try {
        server.start ();
    } catch (GLib.Error e) {
        error ("cannot start the server: %s", e.message);
    }
    check ("the server listens on a port", server.port > 0);
    check ("the token is not trivial", server.token.length >= 32);

    string endpoint = Path.build_filename (dir, "cache", "mdex", "serve.json");
    var published = parse (slurp (endpoint));
    check ("serve.json holds the port and the token",
        published != null && published.get_int_member ("port") == server.port && published.get_string_member ("token") == server.token);
    Posix.Stat info;
    check ("serve.json is readable by its owner only", Posix.stat (endpoint, out info) == 0 && (info.st_mode & 0777) == 0600);

    // A second server must leave the first one's address and token alone, or the open pages lose their server.
    var second = new Mdex.Server ();
    try {
        second.start ();
    } catch (GLib.Error e) {
        // Refusing to start may also be an error.
    }
    var kept = parse (slurp (endpoint));
    check ("a second server leaves serve.json as the first wrote it",
        kept != null && kept.get_int_member ("port") == server.port && kept.get_string_member ("token") == server.token);
    check ("a second server does not listen", second.port == 0);

    var loop = new MainLoop ();
    run.begin ((obj, res) => loop.quit ());
    loop.run ();

    remove_tree (dir);
    print ("%s\n", failures == 0 ? "all passed" : "%d failed".printf (failures));
    return failures == 0 ? 0 : 1;
}
