namespace Mdex {
    /**
     * Window chrome: header bar, editor/preview split pane, export menu,
     * theme follow. File I/O, autosave, CLI input and plugin scanning live
     * in Application; this class only drives the UI and the JS bridge.
     */
    public class MainWindow : Gtk.ApplicationWindow {
        public Editor editor;
        public Preview preview;
        private bool preview_focused_last = false;
        private string session = "Mdex";
        private string project = "";

        private Gtk.MenuButton export_button;
        private Gtk.Label subtitle_label;
        private Gtk.ToggleButton comments_button;
        private Gtk.Overlay overlay;
        private SimpleActionGroup export_actions;
        private CommentsPane comments_pane;
        private Comments? comments = null;
        private GLib.FileMonitor? comments_monitor = null;
        private Gtk.ToggleButton criteria_button;
        private CoveragePane criteria_pane;
        private string? plan_path = null;
        private string ticket_name = "";
        private GLib.FileMonitor? plan_monitor = null;
        // The pane opens by itself the first time a window shows a ticket with a plan, and after that only on the button.
        private bool criteria_opened = false;
        private Gtk.Popover comment_popover;
        private Gtk.Label comment_quote;
        private Gtk.Entry comment_entry;
        private string comment_target = "";
        private int comment_occurrence = 1;

        /** Fired once the preview has loaded shell.html and the bridge is live. */
        public signal void preview_ready ();
        /** Fired when the user picks a file to open via the header button. */
        public signal void open_requested (GLib.File file);
        /** Fired when the user wants a file in a window of its own; this window keeps its document. */
        public signal void open_in_new_window_requested (GLib.File file);
        /** Fired when the user picks a location for a new file; it does not exist yet. */
        public signal void new_requested (GLib.File file);
        /** Fired when the user picks where to write a copy of the current text; the window keeps its document. */
        public signal void copy_requested (GLib.File file);
        /** Fired when the user wants an empty scratch buffer, autosaved to the cache rather than a file. */
        public signal void scratch_requested ();
        /** Fired on every edit, for the Application to debounce into an autosave. */
        public signal void text_changed (string text);
        /** Fired when the user confirms publishing the buffer to their blog. */
        public signal void publish_requested (string text);
        /** Fired when the user asks for a snapshot of the buffer. */
        public signal void snapshot_requested (string text);
        /** Fired after an export lands on the clipboard: a version went out, so it is worth keeping. */
        public signal void export_done (string text);
        /** Fired after a PDF is written, so the application can reveal it in the file manager. */
        public signal void pdf_exported (GLib.File file);
        /** Fired when the user opens the revisions window. */
        public signal void revisions_requested (string text);
        /** Fired when the user takes the offer to replace unsaved edits with the text now on disk. */
        public signal void reload_requested (string text);

        public MainWindow (Gtk.Application app) {
            Object (application: app);
        }

        construct {
            default_width = 1100;
            default_height = 720;
            // Wayland matches the app id to the .desktop file for this, but X11
            // needs it stated.
            icon_name = "com.github.svandragt.mdex";

            var title_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 0) {
                valign = Gtk.Align.CENTER,
            };
            var title_label = new Gtk.Label ("Mdex") {
                css_classes = { "title" },
            };
            subtitle_label = new Gtk.Label ("Scratch") {
                css_classes = { "subtitle", "dim-label" },
            };
            title_box.append (title_label);
            title_box.append (subtitle_label);

            var header = new Gtk.HeaderBar () {
                title_widget = title_box,
            };

            var scratch_button = new Gtk.Button.from_icon_name ("document-new-symbolic") {
                tooltip_text = "New scratch",
            };
            scratch_button.clicked.connect (() => scratch_requested ());
            header.pack_start (scratch_button);

            var new_button = new Gtk.Button.from_icon_name ("document-save-as-symbolic") {
                tooltip_text = "New file…",
            };
            new_button.clicked.connect (on_new_clicked);
            header.pack_start (new_button);

            var copy_button = new Gtk.Button.from_icon_name ("document-save-symbolic") {
                tooltip_text = "Save a copy…",
            };
            copy_button.clicked.connect (on_copy_clicked);
            header.pack_start (copy_button);

            var open_button = new Gtk.Button.from_icon_name ("document-open-symbolic") {
                tooltip_text = "Open…",
            };
            open_button.clicked.connect (on_open_clicked);
            header.pack_start (open_button);

            var revisions_button = new Gtk.Button.from_icon_name ("document-open-recent-symbolic") {
                tooltip_text = "Revisions…",
            };
            revisions_button.clicked.connect (() => revisions_requested (editor.get_text ()));
            header.pack_start (revisions_button);

            export_button = new Gtk.MenuButton () {
                label = "Export",
                tooltip_text = "Export",
                sensitive = false,
            };
            header.pack_end (export_button);

            // pack_end stacks right to left, so this lands left of Export.
            // Without mp there is nothing to publish through, so the button
            // stays hidden rather than offering an action that can only fail.
            var publish_button = new Gtk.Button.from_icon_name ("document-send-symbolic") {
                tooltip_text = "Publish to blog",
                visible = GLib.Environment.find_program_in_path ("mp") != null,
            };
            publish_button.clicked.connect (confirm_publish);
            header.pack_end (publish_button);

            comments_button = new Gtk.ToggleButton () {
                icon_name = "mail-message-new-symbolic",
                tooltip_text = "Comments",
            };
            header.pack_end (comments_button);

            // Shown only while the open document is a ticket with a plan beside it.
            criteria_button = new Gtk.ToggleButton () {
                icon_name = "view-list-ordered-symbolic",
                tooltip_text = "Criteria",
                visible = false,
            };
            header.pack_end (criteria_button);

            set_titlebar (header);

            editor = new Editor ();
            preview = new Preview ();

            var paned = new Gtk.Paned (Gtk.Orientation.HORIZONTAL) {
                start_child = editor,
                end_child = preview,
                resize_start_child = true,
                resize_end_child = true,
                shrink_start_child = false,
                shrink_end_child = false,
            };

            paned.hexpand = true;
            comments_pane = new CommentsPane () {
                visible = false,
            };
            comments_button.bind_property ("active", comments_pane, "visible");
            var body = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
            criteria_pane = new CoveragePane () {
                visible = false,
            };
            criteria_button.bind_property ("active", criteria_pane, "visible");
            body.append (paned);
            body.append (criteria_pane);
            body.append (comments_pane);

            overlay = new Gtk.Overlay () {
                child = body,
            };
            set_child (overlay);

            paned.position = default_width / 2;

            editor.text_changed.connect (() => {
                string text = editor.get_text ();
                preview.queue_render (text);
                text_changed (text);
            });
            editor.match_selected.connect ((text, n) => preview.reveal.begin (text, n));
            editor.reload_requested.connect ((text) => reload_requested (text));

            build_comment_popover ();
            preview.comment_requested.connect (ask_comment);
            preview.comment_opened.connect ((id) => {
                // The button drives the pane's visibility, so flipping it keeps the two in step.
                comments_button.active = true;
                comments_pane.select (id);
            });
            // A render replaces the page content and with it the marks.
            preview.rendered.connect (() => refresh_marks.begin ());
            // Each pane keeps its selection when it loses focus, so the one focused last says which an export takes.
            var editor_focus = new Gtk.EventControllerFocus ();
            editor_focus.enter.connect (() => preview_focused_last = false);
            editor.view.add_controller (editor_focus);
            var preview_focus = new Gtk.EventControllerFocus ();
            preview_focus.enter.connect (() => preview_focused_last = true);
            preview.add_controller (preview_focus);
            comments_pane.changed.connect (() => refresh_comments.begin ());
            criteria_pane.quote_activated.connect ((quote) => preview.reveal_quote.begin (quote, 1, true));
            criteria_pane.plan_requested.connect (() => {
                if (plan_path != null) {
                    open_in_new_window_requested (GLib.File.new_for_path (plan_path));
                }
            });
            comments_pane.quote_activated.connect ((quote, occurrence) => {
                // shortcut: no editor selection, the stored quote is rendered text with no source position; map it back if wanted.
                preview.reveal_quote.begin (quote, occurrence);
            });

            export_actions = new SimpleActionGroup ();
            insert_action_group ("export", export_actions);

            var edit_actions = new SimpleActionGroup ();
            var unwrap_action = new SimpleAction ("unwrap", null);
            unwrap_action.activate.connect (() => do_unwrap ());
            edit_actions.add_action (unwrap_action);
            var new_action = new SimpleAction ("new", null);
            new_action.activate.connect (() => on_new_clicked ());
            edit_actions.add_action (new_action);
            var copy_action = new SimpleAction ("copy", null);
            copy_action.activate.connect (() => on_copy_clicked ());
            edit_actions.add_action (copy_action);
            var open_action = new SimpleAction ("open", null);
            open_action.activate.connect (() => on_open_clicked ());
            edit_actions.add_action (open_action);
            var scratch_action = new SimpleAction ("scratch", null);
            scratch_action.activate.connect (() => scratch_requested ());
            edit_actions.add_action (scratch_action);
            var snapshot_action = new SimpleAction ("snapshot", null);
            snapshot_action.activate.connect (() => snapshot_requested (editor.get_text ()));
            edit_actions.add_action (snapshot_action);
            var revisions_action = new SimpleAction ("revisions", null);
            revisions_action.activate.connect (() => revisions_requested (editor.get_text ()));
            edit_actions.add_action (revisions_action);
            insert_action_group ("edit", edit_actions);

            // Printing needs the native path, so this is built in, not a JavaScript exporter.
            // It lives in the window's group, so a plugin exporter with the id "pdf" cannot replace it.
            var pdf_action = new SimpleAction ("export-pdf", null);
            pdf_action.activate.connect (() => run_pdf_export.begin ());
            add_action (pdf_action);

            Granite.Settings.get_default ().notify["prefers-color-scheme"].connect (update_theme);
            sync_local_theme ();
            preview_ready.connect (update_theme);

            init_preview.begin ();
        }

        private async void init_preview () {
            try {
                yield preview.load_shell ();
            } catch (GLib.Error e) {
                warning ("failed to load preview shell: %s", e.message);
                return;
            }
            // "application" isn't set until after construct{} returns (it's
            // not a construct property), so the accel has to wait until here,
            // once the yield above has actually suspended past construction.
            application.set_accels_for_action ("edit.unwrap", { "<Control><Shift>u" });
            application.set_accels_for_action ("edit.new", { "<Control>n" });
            application.set_accels_for_action ("edit.copy", { "<Control><Shift>s" });
            application.set_accels_for_action ("edit.open", { "<Control>o" });
            application.set_accels_for_action ("edit.scratch", { "<Control><Shift>n" });
            application.set_accels_for_action ("edit.snapshot", { "<Control>s" });
            application.set_accels_for_action ("edit.revisions", { "<Control>h" });
            preview_ready ();
        }

        public string get_text () {
            return editor.get_text ();
        }

        public void set_text (string text) {
            editor.set_text (text);
            preview.queue_render (text);
        }

        public void set_subtitle (string text) {
            subtitle_label.label = text;
            refresh_title ();
        }

        /** Names the session this window belongs to, so its title tells it apart from other windows' in a window list. */
        public void set_session (string name) {
            session = name;
            refresh_title ();
        }

        /** Puts the project name first in the title, so a window list shows which project a document belongs to. */
        public void set_project (string name) {
            project = name.strip ();
            refresh_title ();
        }

        private void refresh_title () {
            title = (project != "" ? project + " — " : "") + subtitle_label.label + " — " + session;
        }

        public void show_toast (string title) {
            var toast = new Granite.Toast (title);
            overlay.add_overlay (toast);
            toast.send_notification ();
        }

        /** Tells the user the file changed under unsaved edits; Reload fires reload_requested with the disk text. */
        public void offer_reload (string text) {
            editor.offer_reload (text);
        }

        /** Points the comments at a document's sidecar; null is the scratch buffer. */
        public void set_document (string? path) {
            editor.withdraw_reload_offer ();
            string file = Comments.path_for (path);
            comments = new Comments (file);
            comments_pane.use (file);

            if (comments_monitor != null) {
                comments_monitor.cancel ();
            }
            // The sidecar may not exist yet; watching its directory is how its creation is noticed.
            DirUtils.create_with_parents (Path.get_dirname (file), 0700);
            try {
                comments_monitor = GLib.File.new_for_path (file).monitor_file (GLib.FileMonitorFlags.NONE, null);
                comments_monitor.changed.connect ((f, other, event) => {
                    if (event == GLib.FileMonitorEvent.CHANGES_DONE_HINT
                        || event == GLib.FileMonitorEvent.CREATED
                        || event == GLib.FileMonitorEvent.DELETED) {
                        refresh_comments.begin ();
                    }
                });
            } catch (GLib.Error e) {
                warning ("cannot watch %s: %s", file, e.message);
            }

            if (plan_monitor != null) {
                plan_monitor.cancel ();
                plan_monitor = null;
            }
            plan_path = path != null ? Coverage.plan_path_for (path) : null;
            ticket_name = path != null ? Path.get_basename (path) : "";
            if (plan_path != null) {
                // The plan may not exist yet; its directory is the ticket's, so its creation is noticed too.
                try {
                    plan_monitor = GLib.File.new_for_path (plan_path).monitor_file (GLib.FileMonitorFlags.NONE, null);
                    plan_monitor.changed.connect ((f, other, event) => {
                        if (event == GLib.FileMonitorEvent.CHANGES_DONE_HINT
                            || event == GLib.FileMonitorEvent.CREATED
                            || event == GLib.FileMonitorEvent.DELETED) {
                            refresh_marks.begin ();
                        }
                    });
                } catch (GLib.Error e) {
                    warning ("cannot watch %s: %s", plan_path, e.message);
                }
            }
            refresh_marks.begin ();
        }

        /** Coverage goes first: a comment's mark is then wrapped inside it, so the comment stays the tooltip under the pointer. */
        private async void refresh_marks () {
            yield refresh_coverage ();
            yield refresh_comments ();
        }

        /** Marks what the ticket's plan covers in the preview and lists the criteria in the pane. A document with no plan beside it has neither. */
        private async void refresh_coverage () {
            // A paused preview shows only a selection being printed, where most marks would read as missing;
            // the render that restores the page refreshes them.
            if (preview.paused) {
                return;
            }
            if (plan_path == null) {
                criteria_button.visible = false;
                criteria_button.active = false;
                return;
            }
            Coverage? plan = null;
            try {
                string text;
                FileUtils.get_contents (plan_path, out text);
                plan = Coverage.parse (text);
            } catch (GLib.FileError e) {
                // No readable plan: the ticket shows as any document does.
            }
            criteria_button.visible = plan != null;
            if (plan == null) {
                criteria_button.active = false;
            } else if (!criteria_opened) {
                criteria_opened = true;
                criteria_button.active = true;
            }
            // A plan that quotes nothing of the ticket would flag every paragraph of its description.
            bool names_something = plan != null && plan.quotes_ticket (ticket_name);
            Gee.Set<string>? lost = yield preview.mark_coverage (names_something ? plan : null, ticket_name);
            criteria_pane.show_plan (plan, ticket_name, lost);
        }

        /** Marks the open comments' quotes in the preview, then shows the list with the ones not found flagged. */
        private async void refresh_comments () {
            // A paused preview shows only a selection being printed, where most marks would read as missing;
            // the render that restores the page refreshes them.
            if (preview.paused) {
                return;
            }
            // One read of the sidecar serves the marks and the pane; null is a file that cannot be read.
            Gee.List<Comment>? all = comments != null ? comments.list () : new Gee.ArrayList<Comment> ();
            Comment[] open = {};
            if (all != null) {
                foreach (var c in all) {
                    if (c.status == "open") {
                        open += c;
                    }
                }
            }
            bool[] found = yield preview.mark_quotes (open);
            // No flags until the page has loaded; the first render marks again.
            Gee.Set<string>? lost = null;
            if (found.length == open.length) {
                lost = new Gee.HashSet<string> ();
                for (int i = 0; i < open.length; i++) {
                    if (!found[i]) {
                        lost.add (open[i].effective_quote ());
                    }
                }
            }
            comments_pane.show_comments (all, lost);
        }

        private void build_comment_popover () {
            comment_quote = new Gtk.Label ("") {
                xalign = 0,
                wrap = true,
                lines = 2,
                ellipsize = Pango.EllipsizeMode.END,
                max_width_chars = 40,
                css_classes = { "dim-label" },
            };
            comment_entry = new Gtk.Entry () {
                placeholder_text = "Comment",
                width_chars = 40,
            };
            comment_entry.activate.connect (save_comment);
            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 6) {
                margin_top = 8,
                margin_bottom = 8,
                margin_start = 8,
                margin_end = 8,
            };
            box.append (comment_quote);
            box.append (comment_entry);
            comment_popover = new Gtk.Popover () {
                child = box,
                position = Gtk.PositionType.BOTTOM,
            };
            comment_popover.set_parent (preview);
        }

        /** The page sends only the selected text, not where it is, so the popover hangs from the top middle of the preview. */
        private void ask_comment (string quote, int occurrence) {
            comment_target = quote;
            comment_occurrence = occurrence;
            comment_quote.label = quote;
            comment_entry.text = "";
            comment_popover.pointing_to = Gdk.Rectangle () {
                x = preview.get_width () / 2,
                y = 24,
                width = 1,
                height = 1,
            };
            comment_popover.popup ();
            comment_entry.grab_focus ();
        }

        private void save_comment () {
            string body = comment_entry.text;
            comment_popover.popdown ();
            // Counts comments of every status: a document whose comments are all closed already knows the pane.
            bool first = comments != null && comments.load ().is_empty;
            if (comments != null && comments.add (comment_target, body, comment_occurrence) != null) {
                if (first) {
                    comments_button.active = true;
                }
                refresh_comments.begin ();
                return;
            }
            show_toast (body.strip () == ""
                ? "Comment not saved: it has no text"
                : "Comment not saved: the comments file cannot be read or written");
        }

        public override void dispose () {
            if (comment_popover != null && comment_popover.get_parent () != null) {
                comment_popover.unparent ();
            }
            base.dispose ();
        }

        private bool is_dark () {
            return Granite.Settings.get_default ().prefers_color_scheme
                == Granite.Settings.ColorScheme.DARK;
        }

        private void sync_local_theme () {
            bool dark = is_dark ();
            Gtk.Settings.get_default ().gtk_application_prefer_dark_theme = dark;
            editor.update_style_scheme (dark);
        }

        /** Also pushes the theme into the preview — only safe once the page has loaded. */
        private void update_theme () {
            sync_local_theme ();
            preview.set_theme.begin (is_dark ());
        }

        /** Rewrites the buffer with unwrapped text, as one undo step. */
        private void do_unwrap () {
            if (!editor.view.editable) {
                return;
            }
            Gdk.Rectangle visible;
            editor.view.get_visible_rect (out visible);
            Gtk.TextIter top_iter;
            editor.view.get_iter_at_location (out top_iter, visible.x, visible.y);
            int top_line = top_iter.get_line ();

            editor.buffer.begin_user_action ();
            editor.buffer.text = Editor.unwrap (editor.get_text ());
            editor.buffer.end_user_action ();

            Gtk.TextIter scroll_iter;
            editor.buffer.get_iter_at_line (out scroll_iter, top_line);
            editor.view.scroll_to_iter (scroll_iter, 0, false, 0, 0);
        }

        private void on_new_clicked () {
            var dialog = new Gtk.FileDialog () {
                title = "New Markdown File",
                initial_name = "untitled.md",
            };
            dialog.save.begin (this, null, (obj, res) => {
                try {
                    var file = dialog.save.end (res);
                    if (file != null) {
                        new_requested (file);
                    }
                } catch (GLib.Error e) {
                    // User cancelled — nothing to create.
                }
            });
        }

        private void on_copy_clicked () {
            var dialog = new Gtk.FileDialog () {
                title = "Save a Copy",
                initial_name = "copy.md",
            };
            dialog.save.begin (this, null, (obj, res) => {
                try {
                    var file = dialog.save.end (res);
                    if (file != null) {
                        copy_requested (file);
                    }
                } catch (GLib.Error e) {
                    // User cancelled — nothing to copy.
                }
            });
        }

        /** Asks where to keep an untitled document; null when the user cancels. */
        public async GLib.File? ask_save_location () {
            var dialog = new Gtk.FileDialog () {
                title = "Save Markdown File",
                initial_name = "untitled.md",
            };
            try {
                return yield dialog.save (this, null);
            } catch (GLib.Error e) {
                return null;
            }
        }

        private void on_open_clicked () {
            var dialog = new Gtk.FileDialog () {
                title = "Open Markdown File",
            };
            dialog.open.begin (this, null, (obj, res) => {
                try {
                    var file = dialog.open.end (res);
                    if (file != null) {
                        open_requested (file);
                    }
                } catch (GLib.Error e) {
                    // User cancelled, or the picker failed — nothing to recover.
                }
            });
        }

        /** The file name the PDF save dialog offers for a document: its name with the extension swapped for .pdf. */
        public static string pdf_name (string document) {
            if (document == "") {
                return "untitled.pdf";
            }
            int dot = document.last_index_of_char ('.');
            return (dot > 0 ? document.substring (0, dot) : document) + ".pdf";
        }

        /** Builds the export menu from window.mdex.list(). Call after plugins are injected. */
        public async void build_export_menu () {
            var menu = new GLib.Menu ();
            add_exporters (menu, yield preview.list ());
            menu.append ("Export to PDF…", "win.export-pdf");
            export_button.menu_model = menu;
            export_button.sensitive = true;
        }

        /** Adds an entry per exporter in json to menu. A list that does not parse adds none. */
        private void add_exporters (GLib.Menu menu, string json) {
            Json.Node? root = null;
            try {
                var parser = new Json.Parser ();
                parser.load_from_data (json);
                root = parser.get_root ();
            } catch (GLib.Error e) {
                warning ("could not parse exporter list: %s", e.message);
                return;
            }
            if (root == null || root.get_node_type () != Json.NodeType.ARRAY) {
                return;
            }

            foreach (unowned Json.Node item in root.get_array ().get_elements ()) {
                unowned Json.Object obj = item.get_object ();
                string id = obj.get_string_member ("id");
                string label = obj.get_string_member ("label");

                var action = new SimpleAction (id, null);
                action.activate.connect (() => run_export.begin (id, label));
                export_actions.add_action (action);

                menu.append (label, "export." + id);

                string? accel = accel_for_id (id);
                if (accel != null) {
                    application.set_accels_for_action ("export." + id, { accel });
                }
            }
        }

        private string? accel_for_id (string id) {
            switch (id) {
                case "github":
                    return "<Control><Shift>g";
                case "slack":
                    return "<Control><Shift>s";
                case "adf":
                    return "<Control><Shift>j";
                default:
                    return null;
            }
        }

        /** Publishing is live and can't be undone, so it asks first. */
        private void confirm_publish () {
            var dialog = new Gtk.AlertDialog ("Publish this post to your blog?") {
                detail = "It goes live immediately. The first line's heading becomes the title.",
                buttons = { "Cancel", "Publish" },
                cancel_button = 0,
                default_button = 1,
            };
            dialog.choose.begin (this, null, (obj, res) => {
                try {
                    if (dialog.choose.end (res) == 1) {
                        publish_requested (editor.get_text ());
                    }
                } catch (GLib.Error e) {
                    // Dismissed — nothing to publish.
                }
            });
        }

        private async void run_pdf_export () {
            // Read before the dialog opens, so the selection is the one the user made.
            string? selection = yield selected_markdown ();
            var dialog = new Gtk.FileDialog () {
                title = "Export to PDF",
                initial_name = pdf_name (ticket_name),
            };
            GLib.File? file;
            try {
                file = yield dialog.save (this, null);
            } catch (GLib.Error e) {
                // User cancelled, or the picker failed — nothing is written.
                return;
            }
            if (file == null) {
                return;
            }
            yield save_pdf (file, selection);
        }

        /**
         * The selection in the pane focused last, else the other pane's, else null. A preview selection gives the
         * Markdown of the blocks it touches.
         */
        public async string? selected_markdown () {
            string? editor_selection = editor.get_selected_text ();
            if (preview_focused_last || editor_selection == null) {
                return (yield preview.selected_source ()) ?? editor_selection;
            }
            return editor_selection;
        }

        /** Prints the preview to file as a PDF and says how it went. With a selection, prints only that Markdown. */
        public async void save_pdf (GLib.File file, string? selection = null) {
            try {
                if (selection != null) {
                    preview.paused = true;
                    yield preview.render (selection);
                }
                try {
                    yield preview.export_pdf (file);
                } finally {
                    if (selection != null) {
                        preview.paused = false;
                        yield preview.render (editor.get_text ());
                    }
                }
                show_toast ("Exported to %s".printf (file.get_basename ()));
                export_done (editor.get_text ());
                pdf_exported (file);
            } catch (GLib.Error e) {
                warning ("export to PDF failed: %s", e.message);
                show_toast ("Export to PDF failed");
            }
        }

        private async void run_export (string id, string label) {
            try {
                string? selection = yield selected_markdown ();
                string json = yield preview.run (id, selection ?? editor.get_text ());

                Json.Node? root = null;
                try {
                    var parser = new Json.Parser ();
                    parser.load_from_data (json);
                    root = parser.get_root ();
                } catch (GLib.Error e) {
                    warning ("could not parse export result: %s", e.message);
                    show_toast ("Export to %s failed".printf (label));
                    return;
                }
                if (root == null || root.get_node_type () != Json.NodeType.OBJECT) {
                    warning ("export %s returned no result", id);
                    show_toast ("Export to %s failed".printf (label));
                    return;
                }
                unowned Json.Object obj = root.get_object ();
                if (!obj.has_member ("text")) {
                    warning ("export %s returned no text", id);
                    show_toast ("Export to %s failed".printf (label));
                    return;
                }
                string text = obj.get_string_member ("text");
                string html = obj.has_member ("html") ? obj.get_string_member ("html") : "";

                var clipboard = Gdk.Display.get_default ().get_clipboard ();
                if (html != "") {
                    // Slack's composer parses pasted plain text as markdown unreliably, so
                    // offer the HTML flavour first for targets that accept rich text.
                    var html_provider = new Gdk.ContentProvider.for_bytes ("text/html", new GLib.Bytes (html.data));
                    var text_value = GLib.Value (typeof (string));
                    text_value.set_string (text);
                    var text_provider = new Gdk.ContentProvider.for_value (text_value);
                    var union = new Gdk.ContentProvider.union ({ html_provider, text_provider });
                    clipboard.set_content (union);
                } else {
                    clipboard.set_text (text);
                }
                show_toast ((selection != null ? "Copied selection as %s" : "Copied %s to clipboard").printf (label));
                export_done (editor.get_text ());
            } catch (GLib.Error e) {
                warning ("export %s failed: %s", id, e.message);
                show_toast ("Export to %s failed".printf (label));
            }
        }
    }
}
