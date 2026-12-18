// Hide a rootful Xwayland window from the Wayland output; X11 apps keep drawing
// into its X server, but the KMS mirror no longer captures the Xwayland window
// itself (which would otherwise recurse).
function hideIfXwayland(w) {
    if (!w) return;
    var cap = w.caption || "";
    if (cap.indexOf("Xwayland on :") === 0) {
        w.minimized = true;
    }
}
function minimizeExisting() {
    var wins = workspace.windowList ? workspace.windowList() : workspace.clientList();
    for (var i = 0; i < wins.length; ++i) hideIfXwayland(wins[i]);
}
if (workspace.windowAdded) workspace.windowAdded.connect(hideIfXwayland);
minimizeExisting();
