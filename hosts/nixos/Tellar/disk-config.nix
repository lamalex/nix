{ ... }:
{
  # Boots with either BIOS or UEFI firmware. Pinned by serial: the internal
  # WD Green shows up as sdb while card-reader slots take sda and sdc.
  disko.devices.disk.main = {
    type = "disk";
    device = "/dev/disk/by-id/ata-WDC_WD10EARX-00N0YB0_WD-WMC0T0528067";
    content = {
      type = "gpt";
      partitions = {
        bios = {
          size = "1M";
          type = "EF02";
        };
        esp = {
          size = "512M";
          type = "EF00";
          content = {
            type = "filesystem";
            format = "vfat";
            mountpoint = "/boot";
            mountOptions = [ "umask=0077" ];
          };
        };
        swap = {
          size = "8G";
          content.type = "swap";
        };
        root = {
          size = "100%";
          content = {
            type = "filesystem";
            format = "ext4";
            mountpoint = "/";
          };
        };
      };
    };
  };
}
