{ pkgs, ... }:
{
  services.udev.packages = [
    (pkgs.writeTextFile {
      name = "battlestation-hid-udev-rules";
      # logind's 73-seat-late.rules must see the uaccess tag.
      destination = "/lib/udev/rules.d/72-battlestation-hid.rules";
      text = ''
        # Pulsar X2 CrazyLight and 8K receiver
        SUBSYSTEM=="hidraw", SUBSYSTEMS=="usb", ATTRS{idVendor}=="3710", ATTRS{idProduct}=="3414", TAG+="uaccess"
        SUBSYSTEM=="hidraw", SUBSYSTEMS=="usb", ATTRS{idVendor}=="3710", ATTRS{idProduct}=="5406", TAG+="uaccess"

        # Pulsar firmware update modes (reported IDs)
        SUBSYSTEM=="hidraw", SUBSYSTEMS=="usb", ATTRS{idVendor}=="3554", ATTRS{idProduct}=="f403", TAG+="uaccess"
        SUBSYSTEM=="hidraw", SUBSYSTEMS=="usb", ATTRS{idVendor}=="3554", ATTRS{idProduct}=="f40a", TAG+="uaccess"

        # Keychron Q3 HE over USB, as a fallback for QMK detection
        SUBSYSTEM=="hidraw", SUBSYSTEMS=="usb", ATTRS{idVendor}=="3434", ATTRS{idProduct}=="0b31", TAG+="uaccess"
      '';
    })
  ];
}
