# 098 — Run one start, stop, or removal of the background service at a time

**Status.** Accepted. Amends 051 and 085.

**Context.** `vaultsync start`, `stop` and the service's removal (`uninstall`) each look at the service manager and act on what they see: load the job, leave it alone, stop it, remove it. Nothing made two of them wait for each other (#290's third point). launchd refuses a `launchctl bootstrap` of a job that is already loaded ("Bootstrap failed: 5: Input/output error", exit 5, measured on macOS 27.2). So on macOS 27.2, after `vaultsync stop`, two `vaultsync start` at once failed three times out of three: both found the job gone and loaded it, launchd refused the second load, and one start said it could not start while the service ran. The menu's start runs in a process group of its own and outlives a Quit (decision 057), so a reopened menu or a terminal can start beside it. Since decision 085 a start waits up to about 20 s for the agent's answer, which widened the window. A start in the instant a removal took the service away could also load it again (traced, not measured): on a Mac a bootstrap of the file the removal had not removed yet, a job launchd then keeps until the logout; under systemd an `enable --now` between the removal's `disable --now` and the unit file's removal, a unit that then runs without its file until it is stopped.

**Decision.**
1. **One look-and-act at a time.** start, stop and the service's removal take `start.lock` in VaultSync's folder for their look-and-act only:
   - start for its look and its load or leave (`service.start`), and on a Mac once more for decision 085's guard, which may load the job afresh. The guard does not wait for the lock: where another command holds it, that command acts on the service right now and what it leaves stands, so the guard does not look, and start says that another start, stop or removal is at work. Under systemd the guard has nothing to look at again and takes no lock;
   - stop for `service.stop`;
   - the removal for `service.uninstall`.

   start lets the lock go before it waits for the agent's answer. A stop, which a person reaches for when a start hangs, never queues behind that wait.
2. **A bounded wait, said in a terminal and ended by Ctrl-C.** A command that finds the lock held waits for it, at most the longest one look-and-act can take, with a margin:
   - 45 s on a Mac. The longest step is a stop's, or a load afresh's, wait for a booted-out job to go: `launchdJobGone` looks 300 times, 100 ms apart, which is 30 s and the time each `launchctl print` takes, after a `bootout` that may itself take a moment. The bound assumes these stay under 45 s together. Where measured, a run went about 5 s after its `bootout` (macOS 12.7.6 and 27.2, decision 085), and once about 10.5 s after the stop's disable (macOS 27.2, while this change was measured).
   - 105 s under systemd: `disable --now` waits for the unit's stop, at most its stop timeout. The unit sets none, and `systemctl --user show` reads `TimeoutStopUSec=1min 30s` on the real unit (measured on Linux). The bound assumes no step takes longer than that and 15 s; stops measured there took under a second.

   A command that has to wait says so once where its output is a terminal: that another start, stop or removal of the background service is in progress, and how long it waits at most. The line is for a person who watches the command. The menu and a script read the command's output through a pipe or a file, get no such line, and read its answer alone; they wait and end the same. On a Mac the menu shows a start's words in four lines (#502), and the wait line pushed the answer out of them: "does not answer yet" was cut. Ctrl-C, or a termination signal, ends the wait, and the command then touches nothing, also once the lock comes free: start and stop say that nothing was changed, and uninstall that the service was not removed (and, where it already is, that the menu-bar icon's start at login was). Past the wait the command refuses, touches nothing of the service, says that another start, stop or removal is at work, and says to run it again. It never goes on without the lock. A holder slower than the bound makes the waiter refuse while it still acts, which changes nothing. The wait asks once a second.
3. **A start that waited takes what whoever held the lock left.** A running job is left alone, also before its run has taken the engine lock. Where the holder was another start, that is the run it has just loaded, which decision 085's look alone would load afresh in its first moment. Where it was a stop that could not stop the job, the run is left alone too: a run that does not sync is said as before, and decision 085's guard still loads a job that goes away. A job that is stopped or gone is loaded. After a removal the service is not installed, and start says so.
4. **A stop or a removal during a start's answer wait stands.** Where that wait ends without an answer and the service is as `vaultsync stop` leaves it (the job disabled on a Mac, the unit disabled under systemd), start says that the service was stopped while it waited, refuses, and its guard loads nothing. Where the service's file is gone, start says that the service was removed while it waited and to run setup to set it up again, and loads nothing; it used to load the file the removal had taken away and print launchd's error.
5. **The file.** `start.lock` is taken as the module's other locks are (decision 051: `O_NOFOLLOW`, never through a link) and never makes VaultSync's folder: without the folder nothing is set up here, nobody holds the lock, and the command goes on and says what it finds. The service's own run never takes it. A `start.lock` that cannot be taken at all is said before anything is changed, by `uninstall` before it asks anything and before the menu-bar icon's start at login, with the way out for each cause:
   - a link or a directory in its place: remove it, VaultSync makes the file again;
   - a file VaultSync may not open, such as one a vaultsync run with sudo made: remove it;
   - a file system without file locks: no VaultSync command can take it there, so stop and uninstall name the service manager's own commands (`launchctl disable` and `bootout`, `systemctl --user disable --now`, then the service's file).

   `uninstall --remove-data` probes it before it asks anything (a held lock is refused at once, with nothing removed), holds it while it takes the folder apart, and removes it last with the other lock files.

**Measured after the change** (unsigned builds of this change):
- **macOS 27.2 (launchd):**
  - After `vaultsync stop`, two starts at once, three times: each time one said "running again" and the other "already running", both exited 0, and one run came up per pair.
  - Two starts beside a running service both said "already running".
  - A start, and a stop 0.3 s into it: the service ended stopped. Where the stop took the lock first, the start came after it and the service ended running: launchd's log shows the order.
  - A stop beside a held `start.lock` waited for it, then stopped the service.
  - Point 3, with `setup.lock` held by a stand-in so that the run waits before its engine lock and gives no answer yet: after a stop, two starts at once. One said "running again", the other waited and said "already running" once the run answered; one run (one pid) throughout, and launchd's log shows no bootout between the two starts' enables.
  - Point 4, the same stand-in: a start, and a stop 2 s into its answer wait. The stop took 3.2 s and stopped the service; the start said that the service was stopped while it waited, and exited 1.
- **Linux (systemd), the same three times:** one "running again" and one "already running".
  - A stop beside a held `start.lock` waited, then stopped.
  - An `uninstall` and a start beside a held `start.lock`: the uninstall removed the service, then the start said the service is not installed and exited 1, with no unit and no unit file left.
  - `uninstall --remove-data` over a folder with `start.lock` removed the folder.
  - Point 4, with `setup.lock` held as above: the stop took 0.16 s; the start said that the service was stopped while it waited, and exited 1 after 9.9 s. Without the stop, the same start said, as before, that the service does not answer yet.

**Why.**
- Two loads at once fail on launchd, and the failing start's words are false: the service runs.
- A load in the instant of a removal leaves a service that nothing removes until the logout, or a unit running without its file. And after `--remove-data`, its runs fail every 10 s.
- The look-and-act is short, so a wait costs a moment. Holding the lock through the answer wait would hold back the stop meant to end a hung start.

**Rejected alternatives.**
- *Holding the lock through start's answer wait.* A stop would queue behind the start it is meant to end.
- *`setup.lock`.* The run waits for it before its engine lock, so a start holding it would hold back the very run it started, and setup would refuse with "another setup is running".
- *`pair.lock`.* It would block the agent's pause and pairing during a start.
- *`state.lock`.* It would block every write of `agent.json`.
- *A lock outside VaultSync's folder.* Decision 051 keeps every lock there.
- *Reading launchctl's exit 5 as "loaded meanwhile".* It covers two starts only on a Mac. It does not cover a start against a removal, or systemd.
- *The wait line on stderr.* The menu shows a failed start's stderr, so a start that waited and then refused would still lose its answer from the four lines.
- *The menu dropping the line from start's words.* The menu would have to know the command's wording, and a script would still get the line.

**Not covered.**
- **setup's own install of the service beside a start** (its bootout and bootstrap). That is setup's to take the same lock, if wanted.
- **A start that comes during another start's answer wait,** after that one's look-and-act. It judges as decision 085 does: a run that has not taken the engine lock yet is loaded afresh.
- **The order of waiters.** Two commands that wait take their turn in no set order.
- **The removal's looks.** `uninstall`'s look at whether `start.lock` can be taken, and `--remove-data`'s probe (decision 051, point 3), each hold it for an instant. On a Mac, a start in that instant counts as one that waited and leaves a running job alone where it would have loaded it afresh. Both looks come before the removal's question, so the person may still answer no; the job left alone runs on.
- **Two folders, two locks.** `start.lock` lies in the folder each command works out for itself, while the service is one per user. On Linux, two commands that work out different folders, such as a menu started with `--state-dir` beside a terminal whose `XDG_STATE_HOME` names another place (`docs/hub.md`, "The menu-bar app's folder on Linux"), take different locks and do not wait for each other. On a Mac the folder is always the same.
- **start's and stop's other waits** (for a booted-out job to go, for the run, for the agent's answer) do not end with Ctrl-C. That is older than this decision; only the wait for `start.lock` does.
- **Released builds** take no part. desktop-v0.2.0's and desktop-v0.3.0's `uninstall --remove-data` (run on Linux over a folder where this build's start had made `start.lock`) removed the service, the command link and every file they know. They kept VaultSync's folder with only `start.lock` in it, said "kept … — it holds files VaultSync did not make" and "✓ VaultSync's own files are removed, but its folder stays (see above).", and exited 0. The folder can be removed by hand. Where this release's run also started its sync engine, `engine-started.lock` stays beside it (decision 086). From the release that carries decision 091 on, an older build's removal refuses beside a newer setup; 0.2.0 and 0.3.0 do not.
- **The menu's two minutes.** The menu-bar app ends its start after two minutes (decision 057). A start waits for `start.lock` at most once, before its own look-and-act; the guard never waits. It passes two minutes only where both that wait and its own steps take nearly all their time: on a Mac 45 s and decision 085's minute and a half, under systemd 105 s and its own waits of about 30 s. The menu then says that the start did not finish. Ended in the wait for the lock, the start changed nothing. Ended inside the guard's load on a Mac, the job stays unloaded until the next start or login, as with any start ended half-way. Every look-and-act measured here took at most a few seconds.

**Links.** #290 (point 3), #502; decisions 051, 057, 085, 091, 093.
