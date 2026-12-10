// Checks which launches take keyboard focus.
//
// An agent runs `setsid -f mdex <file>` with no activation token and must not
// steal focus; a click or a plain launch must still get the window focused.
// A click through the desktop file carries no token either, but GIO sets
// GIO_LAUNCHED_DESKTOP_FILE_PID to the new process's own ID; a process started
// some other way inherits its parent's value.

private int failures = 0;

private void check (string name, bool got, bool want) {
    if (got == want) {
        print ("ok   %s\n", name);
        return;
    }
    failures++;
    print ("FAIL %s\n", name);
}

public static int main (string[] args) {
    string me = ((int) Posix.getpid ()).to_string ();
    check ("path without a token stays in the background", Mdex.wants_focus ("", "", { "mdex", "a.md" }), false);
    check ("path with a token takes focus", Mdex.wants_focus ("tok", "", { "mdex", "a.md" }), true);
    check ("path launched through the desktop file takes focus", Mdex.wants_focus ("", me, { "mdex", "a.md" }), true);
    check ("path with an inherited desktop-file PID stays in the background", Mdex.wants_focus ("", "1", { "mdex", "a.md" }), false);
    check ("no path (resume or stdin) takes focus", Mdex.wants_focus ("", "", { "mdex" }), true);
    check ("--new takes focus", Mdex.wants_focus ("", "", { "mdex", "--new" }), true);
    check ("--new with a token takes focus", Mdex.wants_focus ("tok", "", { "mdex", "--new" }), true);

    return failures == 0 ? 0 : 1;
}
