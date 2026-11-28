# ThinkPad T14s Gen3 (Ryzen 7 PRO 6850U) — KISS 加密笔记本
# Local-first agent workstation: encrypted storage, minimal exposure, rollback.
{ ... }:

{
  imports = [
    ./hardware-configuration.nix
    ../../modules/nixos/base.nix
    ../../modules/nixos/network.nix
    ../../modules/nixos/desktop.nix
    ../../modules/nixos/proxy.nix
  ];

  networking.hostName = "thinkpad";

  # ---------- 24x7 ThinkPad 硬件保护：电池充电阈值 (50%-80%) + Btrfs SSD 减写 ----------
  systemd.services.thinkpad-battery-threshold = {
    description = "Set ThinkPad battery charge thresholds (50%-80%) for 24x7 AC longevity";
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      BAT=/sys/class/power_supply/BAT0
      if [ -w "$BAT/charge_control_start_threshold" ] && [ -w "$BAT/charge_control_end_threshold" ]; then
        echo 0 > "$BAT/charge_control_start_threshold" || true
        echo 80 > "$BAT/charge_control_end_threshold"
        echo 50 > "$BAT/charge_control_start_threshold"
      fi
    '';
  };

  fileSystems."/".options = [ "noatime" "compress=zstd:1" ];
  fileSystems."/home".options = [ "noatime" "compress=zstd:1" ];
  fileSystems."/nix".options = [ "noatime" "compress=zstd:1" ];
  fileSystems."/var/log".options = [ "noatime" "compress=zstd:1" ];

  # ---------- 外接备份盘 ----------
  # 按卷标挂载；nofail + automount 保证没插盘也能正常开机，插上后访问即挂载。
  fileSystems."/mnt/backup" = {
    device = "/dev/disk/by-label/backup";
    fsType = "ext4";
    options = [
      "nofail"
      "noatime"
      "x-gvfs-show"
      "x-gvfs-name=备份盘"
      "x-systemd.automount"
      "x-systemd.idle-timeout=600"
      "x-systemd.device-timeout=10s"
    ];
  };

  system.stateVersion = "26.05";
}
