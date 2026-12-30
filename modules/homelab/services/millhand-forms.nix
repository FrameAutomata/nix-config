# Millhand's form filler: a browser that fills in employers' application forms,
# one process for each connection to a socket. A board's own process holds its
# keys and reaches loopback, so the browser, which is full of strangers' pages,
# gets a user of its own with no keys, no file of this machine's and no address
# on it or the home network. tests/form-filler.nix proves it, Chromium's own
# sandbox included; every setting that opens something says what breaks without
# it. Known and left open, since it shares the host's network namespace: whoever
# breaks out of the browser can read in /proc/self/net which addresses the
# server talks to.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.homelab.services.millhand;
  fence = import ./millhand-fence.nix;

  # Its whole file system: the store, the resolvers, and a /tmp in memory. The
  # host's own sockets are what this is for: IPAddressDeny does not cover them,
  # and the Nix daemon's would build a derivation with the host's network for
  # any user who asks. /etc/resolv.conf has to exist here to be bound over.
  root = pkgs.runCommand "millhand-forms-root" { } ''
    mkdir -p $out/{nix/store,etc,proc,sys,dev,tmp,var/tmp,run,root,home}
    touch $out/etc/resolv.conf
  '';
in
{
  options.homelab.services.millhand.formFiller = lib.mkOption {
    type = lib.types.nullOr lib.types.package;
    default = null;
    description = ''
      Millhand's `packages.<system>.form-filler`, or null for none. No board
      uses it until `millhand-forms <handle> on`.
    '';
  };

  config = lib.mkIf (cfg.enable && cfg.formFiller != null) {
    users.groups.millhand-forms = { };

    systemd.sockets.millhand-forms = {
      description = "Millhand's form filler";
      wantedBy = [ "sockets.target" ];
      socketConfig = {
        ListenStream = "/run/millhand-forms/socket";
        SocketMode = "0660";
        SocketGroup = "millhand-forms";
        Accept = true;
        # A connection over either limit is closed unread, and Millhand tells
        # the person to try again. Two for each board (one user id each) and
        # not one: a run counts until its unit is gone, a moment after its
        # board has read the last line. The queue in front of the limits is
        # everyone's: a board that floods it keeps the others out.
        MaxConnections = 4;
        MaxConnectionsPerSource = 2;
        # PollLimit slows a flood down by itself. This one would stop the socket
        # for good if systemd is reloaded meanwhile, as every switch does.
        TriggerLimitIntervalSec = 0;
      };
    };

    systemd.services."millhand-forms@" = {
      description = "Millhand's form filler, for one connection";
      # A switch must not cut off an application on its way out.
      restartIfChanged = false;
      serviceConfig = fence.hardening // {
        # Without the scope it reaches systemd-udevd, by an abstract socket, and a
        # flood of messages there holds up every device event of the host.
        ExecStart = "${lib.getExe pkgs.python3} -I ${./millhand-forms-scope.py} ${lib.getExe cfg.formFiller}";
        StandardInput = "socket";
        StandardOutput = "socket";
        StandardError = "journal";
        # Or this program, taken over, could push every other service's lines out
        # of the journal. journald allows up to four times this while it has
        # room, so 80 lines a run, 4 MB at the longest: longer than any run.
        LogRateLimitIntervalSec = "20min";
        LogRateLimitBurst = 20;
        # A line may not choose its priority: each has a limit of its own, and
        # one that starts with <0> is written to every open terminal, control
        # codes and all.
        SyslogLevelPrefix = false;
        # Told to stop, and stopped. It exits 0 however a form ended, so a unit
        # that is left as failed really did fail.
        SuccessExitStatus = 143;

        # One dynamic user for every connection; PrivatePIDs, PrivateIPC and a /tmp
        # each are what keep two runs apart. NOT a user per connection: %i is
        # "<n>-<cookie>-<pid>_<pidfd>-<uid>", which on a machine that has been
        # up a while passes the 31 characters a user name may have, and then
        # every connection fails. NOT unset either: the name would be the
        # template's, which is the socket's group. And NOT "millhand-…": two
        # units that name one dynamic user share its uid, and a board's is
        # "millhand-<handle>".
        DynamicUser = true;
        User = "form-filler";
        # NOT PrivateUsers: root owns the namespace it makes, so the watches and
        # namespaces a page's process uses up in there would be root's own.
        PrivatePIDs = true;
        PrivateIPC = true;
        KeyringMode = "private";
        CapabilityBoundingSet = [ "" ];
        AmbientCapabilities = [ "" ];

        # What Chromium's own sandbox is made of, and all three are needed:
        # each page's process gets a user, PID and network namespace, an empty
        # root (chroot) and no capabilities (capset). Without any one of them
        # it does not start at all.
        RestrictNamespaces = [
          "user"
          "pid"
          "net"
        ];
        SystemCallFilter = [
          "@system-service"
          "~@privileged"
          "capset chroot"
          # Allowed to a service by default, and not used here.
          "~@aio @keyring @memlock @resources @setuid"
          "~kcmp name_to_handle_at personality setns userfaultfd"
          "~process_madvise process_vm_readv process_vm_writev"
          "~msgctl msgget msgrcv msgsnd semctl semget semop semtimedop shmat shmctl shmdt shmget"
          "~mq_getsetattr mq_notify mq_open mq_timedreceive mq_timedsend mq_unlink"
        ];
        SystemCallErrorNumber = "EPERM";
        # MemoryDenyWriteExecute cannot be set: Playwright's node and the pages'
        # JavaScript both compile as they run.

        # AF_UNIX for its own processes and for Playwright. Loopback, unlike for
        # a board, is closed too. The interface closes what an address list
        # cannot: any other address of this machine.
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_UNIX"
        ];
        IPAddressDeny = fence.privateNetworks ++ [ "localhost" ];
        # Nor may it take the port of a board that is restarting.
        SocketBindDeny = "any";
        RestrictNetworkInterfaces = [ config.homelab.lanInterface ];

        RootDirectory = root;
        BindReadOnlyPaths = [
          "/nix/store"
          "/etc/resolv.conf"
        ];
        BindLogSockets = false;
        ProcSubset = "pid";
        ProtectControlGroups = "strict";
        DevicePolicy = "closed";
        # In memory and gone with the unit: what is typed never reaches a disk.
        PrivateTmp = "disconnected";
        # The +: inside RootDirectory. Without it these name the host's, and do
        # nothing.
        InaccessiblePaths = [
          "+/dev/shm"
          "+/dev/mqueue"
          "+/dev/hugepages"
        ];
        NoExecPaths = [
          "+/"
          "+/tmp"
          "+/var/tmp"
        ];
        ExecPaths = [ "+/nix/store" ];

        # A crashed browser's core dump holds the answers. 1, not 0: with 0
        # systemd-coredump still runs and logs the process, with 1 the kernel
        # never starts it.
        LimitCORE = 1;
        MemoryMax = "2G";
        MemorySwapMax = "0";
        # A page's process that runs out of memory is no reason to lose what
        # the employer answered.
        OOMPolicy = "continue";
        OOMScoreAdjust = 500;
        TasksMax = 512;
        # It gives up by itself after 420 seconds, and after 600 more when the
        # employer's site emails the person a code that it has to wait for.
        RuntimeMaxSec = 1140;
        TimeoutStopSec = 10;
      };
    };

    homelab.services.ntfy.privateUnits = [ "millhand-forms" ];
  };
}
