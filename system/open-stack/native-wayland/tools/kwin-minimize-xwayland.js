// Hide a rootful Xwayland window from the Wayland output; X11 apps keep drawing
// into its X server, but the KMS mirror no longer captures the Xwayland window
// itself (which would otherwise recurse).
function findAndMinimize() {
    var wins = workspace.windowList ? workspace.windowList() : workspace.clientList();
    for (var i = 0; i < wins.length; ++i) {
        var w = wins[i];
        var cap = w.caption || "";
        if (cap.indexOf("Xwayland on :") === 0) {
            w.minimized = true;
        }
    }
    return 0;
}
findAndMinimize();
