namespace Mdex {
    /**
     * Serves documents to a browser on 127.0.0.1: the page, a document with its comments and coverage as JSON,
     * writes to its comments, and a version that changes when a document changed on disk. Every route needs the
     * token, and only regular .md files are served, so a leaked token reads no other file.
     */
    public class Server : Object {
        public string token { get; private set; }
        public uint port { get; private set; }

        private delegate string? Write (Comments comments, Json.Object request);

        private Soup.Server soup = new Soup.Server ("server-header", "mdex");

        /** Listens on a free loopback port and publishes it, with the token, in serve.json for `mdex --url`. */
        public void start () throws GLib.Error {
            // Not GLib.Uuid.string_random: it draws from g_random, which is not meant for secrets.
            uint8[] raw = new uint8[16];
            size_t got;
            GLib.File.new_for_path ("/dev/urandom").read ().read_all (raw, out got);
            var hex = new StringBuilder ();
            foreach (uint8 b in raw) {
                hex.append_printf ("%02x", b);
            }
            token = hex.str;
            soup.add_handler ("/api/ping", (s, msg, p, query) => {
                if (allowed (msg, "GET", query)) {
                    reply (msg, 200, "text/plain", "ok");
                }
            });
            soup.add_handler ("/doc", (s, msg, p, query) => {
                if (served_path (msg, query) != null) {
                    try {
                        reply (msg, 200, "text/html; charset=utf-8", Preview.shell_html (true));
                    } catch (GLib.Error e) {
                        reply (msg, 500, "text/plain", e.message);
                    }
                }
            });
            soup.add_handler ("/api/doc", (s, msg, p, query) => {
                string? path = served_path (msg, query);
                if (path != null) {
                    send_doc (msg, path);
                }
            });
            soup.add_handler ("/api/version", (s, msg, p, query) => {
                string? path = served_path (msg, query);
                if (path != null) {
                    reply (msg, 200, "text/plain", version_of (path));
                }
            });
            soup.add_handler ("/api/comment", (s, msg, p, query) => post (msg, query, (comments, request) => {
                var made = comments.add (text_of (request, "quote") ?? "", text_of (request, "body") ?? "", (int) int_of (request, "occurrence").clamp (1, int.MAX));
                return made != null ? "{\"id\":\"%s\"}".printf (made.id) : null;
            }));
            soup.add_handler ("/api/status", (s, msg, p, query) => post (msg, query, (comments, request) =>
                comments.set_status (text_of (request, "id") ?? "", text_of (request, "status") ?? "") ? "{}" : null));
            soup.add_handler ("/api/edit", (s, msg, p, query) => post (msg, query, (comments, request) =>
                comments.edit (text_of (request, "id") ?? "", text_of (request, "body") ?? "") ? "{}" : null));

            soup.listen_local (0, Soup.ServerListenOptions.IPV4_ONLY);
            port = soup.get_uris ().data.get_port ();

            string file = serve_file ();
            DirUtils.create_with_parents (Path.get_dirname (file), 0700);
            FileUtils.set_contents_full (file, "{\"port\":%u,\"token\":\"%s\"}\n".printf (port, token), -1, FileSetContentsFlags.NONE, 0600);
        }

        /** The path as GLib spells it, when it names a regular .md file; null otherwise. The spelling keys the comments, as in `mdex --comments-path`. */
        public static string? doc_path (string? raw) {
            if (raw == null || !Path.is_absolute (raw)) {
                return null;
            }
            string path = GLib.File.new_for_path (raw).get_path ();
            return path.has_suffix (".md") && FileUtils.test (path, FileTest.IS_REGULAR) ? path : null;
        }

        private static string serve_file () {
            return Path.build_filename (GLib.Environment.get_user_cache_dir (), "mdex", "serve.json");
        }

        /** Runs the server until the process is killed. Does nothing when one already answers. */
        public static int serve () {
            uint port;
            string token;
            if (running (out port, out token)) {
                return 0;
            }
            var server = new Server ();
            try {
                server.start ();
            } catch (GLib.Error e) {
                printerr ("mdex: cannot start the server: %s\n", e.message);
                return 1;
            }
            new MainLoop ().run ();
            return 0;
        }

        /** Prints the address of file in the running server, which is started first when none answers. */
        public static int print_url (string? file, string program) {
            if (file == null) {
                printerr ("mdex: --url needs a FILE\n");
                return 1;
            }
            string? path = doc_path (GLib.File.new_for_commandline_arg (file).get_path ());
            if (path == null) {
                printerr ("mdex: %s is not a Markdown file\n", file);
                return 1;
            }
            uint port;
            string token;
            if (!running (out port, out token)) {
                try {
                    Pid pid;
                    // Its own session, so closing the caller's terminal or process group does not stop it.
                    Process.spawn_async (null, { program, "--serve" }, null,
                        SpawnFlags.SEARCH_PATH | SpawnFlags.STDOUT_TO_DEV_NULL | SpawnFlags.STDERR_TO_DEV_NULL,
                        () => { Posix.setsid (); }, out pid);
                } catch (GLib.SpawnError e) {
                    printerr ("mdex: cannot start the server: %s\n", e.message);
                    return 1;
                }
                int tries = 0;
                while (!running (out port, out token)) {
                    if (++tries > 60) {
                        printerr ("mdex: the server did not start\n");
                        return 1;
                    }
                    Thread.usleep (50000);
                }
            }
            print ("http://127.0.0.1:%u/doc?path=%s&token=%s\n", port, Uri.escape_string (path, null, false), token);
            return 0;
        }

        /** Whether the server in serve.json answers its token; false for a file left behind by a crash. */
        private static bool running (out uint port, out string token) {
            port = 0;
            token = "";
            try {
                var parser = new Json.Parser ();
                parser.load_from_file (serve_file ());
                var root = parser.get_root ();
                if (root == null || root.get_node_type () != Json.NodeType.OBJECT || !root.get_object ().has_member ("port")
                    || !root.get_object ().has_member ("token")) {
                    return false;
                }
                port = (uint) root.get_object ().get_int_member ("port");
                token = root.get_object ().get_string_member ("token");
                var session = new Soup.Session () { timeout = 2 };
                var ping = new Soup.Message ("GET", "http://127.0.0.1:%u/api/ping?token=%s".printf (port, token));
                session.send_and_read (ping);
                return ping.status_code == 200;
            } catch (GLib.Error e) {
                return false;
            }
        }

        private bool allowed (Soup.ServerMessage msg, string method, GLib.HashTable<string,string>? query) {
            if (query == null || query["token"] != token) {
                reply (msg, 403, "text/plain", "forbidden");
                return false;
            }
            if (msg.get_method () != method) {
                reply (msg, 405, "text/plain", "method not allowed");
                return false;
            }
            return true;
        }

        /** The document a GET names, or null after the request was refused. */
        private string? served_path (Soup.ServerMessage msg, GLib.HashTable<string,string>? query) {
            if (!allowed (msg, "GET", query)) {
                return null;
            }
            string? path = doc_path (query["path"]);
            if (path == null) {
                reply (msg, 403, "text/plain", "forbidden");
            }
            return path;
        }

        /** Runs a change to the comments of the document the JSON body names; write returns the answer, or null to refuse. */
        private void post (Soup.ServerMessage msg, GLib.HashTable<string,string>? query, Write write) {
            if (!allowed (msg, "POST", query)) {
                return;
            }
            Json.Object? request = null;
            try {
                var parser = new Json.Parser ();
                var body = msg.get_request_body ().flatten ();
                parser.load_from_data ((string) body.get_data (), (ssize_t) body.get_size ());
                if (parser.get_root () != null && parser.get_root ().get_node_type () == Json.NodeType.OBJECT) {
                    request = parser.get_root ().get_object ();
                }
            } catch (GLib.Error e) {
                request = null;
            }
            if (request == null) {
                reply (msg, 400, "text/plain", "bad request");
                return;
            }
            string? path = doc_path (text_of (request, "path"));
            if (path == null) {
                reply (msg, 403, "text/plain", "forbidden");
                return;
            }
            string? answer = write (new Comments (Comments.path_for (path)), request);
            if (answer == null) {
                reply (msg, 400, "text/plain", "refused");
                return;
            }
            reply (msg, 200, "application/json", answer);
        }

        private void send_doc (Soup.ServerMessage msg, string path) {
            string md;
            try {
                FileUtils.get_contents (path, out md);
            } catch (GLib.FileError e) {
                reply (msg, 500, "text/plain", e.message);
                return;
            }
            var all = new Comments (Comments.path_for (path)).list ();
            var doc = new Json.Builder ();
            doc.begin_object ();
            doc.set_member_name ("md");
            doc.add_string_value (md);
            doc.set_member_name ("comments");
            if (all != null) {
                doc.add_value (Preview.quotes_node (all.to_array ()));
            } else {
                doc.add_null_value ();
            }
            doc.set_member_name ("coverage");
            doc.add_value (Preview.coverage_node (plan_for (path), Path.get_basename (path)));
            doc.end_object ();
            reply (msg, 200, "application/json", Json.to_string (doc.get_root (), false));
        }

        /** The plan beside a ticket, when it quotes the ticket: a plan that quotes nothing of it would flag every paragraph. */
        private static Coverage? plan_for (string path) {
            string? plan_path = Coverage.plan_path_for (path);
            if (plan_path == null) {
                return null;
            }
            try {
                string text;
                FileUtils.get_contents (plan_path, out text);
                var plan = Coverage.parse (text);
                return plan.quotes_ticket (Path.get_basename (path)) ? plan : null;
            } catch (GLib.FileError e) {
                return null;
            }
        }

        /**
         * Changes when the document, its comments file or the plan beside a ticket does. A page polls it, because an
         * open stream per page would hold one of the few connections a browser allows to this server.
         */
        private static string version_of (string path) {
            string[] files = { path, Comments.path_for (path) };
            string? plan_path = Coverage.plan_path_for (path);
            if (plan_path != null) {
                files += plan_path;
            }
            string[] parts = {};
            foreach (string file in files) {
                try {
                    var info = GLib.File.new_for_path (file).query_info ("time::modified,time::modified-usec,standard::size", GLib.FileQueryInfoFlags.NONE);
                    parts += "%s.%06u:%s".printf (info.get_attribute_uint64 ("time::modified").to_string (),
                        info.get_attribute_uint32 ("time::modified-usec"), info.get_size ().to_string ());
                } catch (GLib.Error e) {
                    // A file that is not there, such as the comments file of a document nobody commented on, is a value of its own.
                    parts += "-";
                }
            }
            return string.joinv ("|", parts);
        }

        private static void reply (Soup.ServerMessage msg, uint status, string type, string body) {
            msg.set_status (status, null);
            msg.set_response (type, Soup.MemoryUse.COPY, body.data);
        }

        private static string? text_of (Json.Object request, string member) {
            var node = request.get_member (member);
            return node != null && node.get_value_type () == typeof (string) ? node.get_string () : null;
        }

        /** A whole number member, or 1 when it is missing or not a number. */
        private static int64 int_of (Json.Object request, string member) {
            var node = request.get_member (member);
            return node != null && node.get_value_type () == typeof (int64) ? node.get_int () : 1;
        }
    }
}
