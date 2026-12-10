# Creature Configurator

This application generates the config that gets burned into the EEPROM of something from April's Creature Workshop, and burns it with the I2C EEPROM Programmer (creature-controller `firmware/src/programmer`).

Requires macOS 27 and Xcode 27.

## Using it

- Fill in the form. Problems show up under each section as you type, and the **Image** section shows how much of the 60 bytes the controller reads at boot you've used.
- **Program EEPROM** (⌘B) finds the programmer by its USB ID (0666:0010), then loads, burns and verifies the image in one go. The serial log in the inspector shows every command and reply.
- **Read from Chip** (⌘R) loads the configuration on the chip into the form, without writing to it. It uses the programmer's `D` (dump) command, reading 256 bytes at a time and following the image's length bytes to know when to stop. Programmer firmware without `D` gets a slower fallback: the app loads a guess and runs `V`, which reports the first byte that differs and its value on the chip, and repeats until `V` passes (about a second for a typical config).
- **Export** saves a `.bin` (for Serial.app) or a C array. **Open** (⌘O), or drag a `.bin` onto the window, reads one back.

## Limits the firmware imposes

- Serial number and product name: at most 15 ASCII characters each; manufacturer: at most 31 (`usb_descriptors.c`).
- The controller reads only the first **60 bytes** at boot (`eeprom.c`). The serial number, product name and manufacturer must end inside them; custom strings past byte 60 are stored but never read.
- The top 256 bytes of the 32 KB chip hold the power-on-hours odometer; the programmer won't burn over them.

## Talking to the programmer by hand

If you use Serial.app instead: end commands with LF only (not CR LF; after `L<n>` the LF would become the image's first byte), and never send ESC between `L` and `B`. ESC wipes the loaded image but keeps its size, so `B` would burn zeros and `V` would happily verify them.

## Configuration File Format

This table outlines the binary file format used to store USB configuration data, including custom user-defined strings.

| **Offset** | **Size** | **Field**             | **Description**                                                                 |
|------------|----------|-----------------------|---------------------------------------------------------------------------------|
| 0x00       | 4 bytes  | Magic Number           | The ASCII string "HOP!" to identify the file type.                              |
| 0x04       | 2 bytes  | USB VID                | USB Vendor ID, stored as a big-endian 16-bit integer.                           |
| 0x06       | 2 bytes  | USB PID                | USB Product ID, stored as a big-endian 16-bit integer.                          |
| 0x08       | 2 bytes  | Version                | Version in BCD format, stored as two 8-bit values (major and minor).            |
| 0x0A       | 1 byte   | Logging Level          | Logging level, as defined by the application (0 = Fatal, 5 = Verbose).          |
| 0x0B       | 1 byte   | Serial Number Length   | Length of the serial number string in bytes.                                    |
| 0x0C       | N bytes  | Serial Number          | Serial number string in UTF-8 format.                                           |
| 0x0C + N   | 1 byte   | Product Name Length    | Length of the product name string in bytes.                                     |
| N + 1      | M bytes  | Product Name           | Product name string in UTF-8 format.                                            |
| N + M + 1  | 1 byte   | Manufacturer Length    | Length of the manufacturer string in bytes.                                     |
| N + M + 2  | L bytes  | Manufacturer           | Manufacturer string in UTF-8 format.                                            |
| ...        | 1 byte   | Custom String Length   | Length of a custom user-defined string in bytes (repeated for each custom string).|
| ...        | X bytes  | Custom String          | Custom user-defined string in UTF-8 format (repeated for each custom string).    |

- **USB VID/USB PID**: 16-bit values representing the Vendor ID and Product ID of the USB device.
- **Version**: Two bytes stored in BCD format (Binary-Coded Decimal) to represent major and minor versions.
- **Strings**: All strings are stored as length-prefixed UTF-8 encoded data.
- **Custom Strings**: Any number of user-defined strings can be added, each prefixed with its length.
