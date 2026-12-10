namespace Mdex {
    /**
     * Whether a launch should take keyboard focus: a click carries a token or comes through the desktop file,
     * which sets launcher_pid (GIO_LAUNCHED_DESKTOP_FILE_PID) to this process; a plain or --new launch is the user's own.
     */
    public bool wants_focus (string token, string launcher_pid, string[] args) {
        return token != "" || launcher_pid == ((int) Posix.getpid ()).to_string () || args.length <= 1 || args[1] == "--new";
    }
}
