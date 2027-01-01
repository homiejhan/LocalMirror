# LocalMirror

Shows an iPhone's screen in a window on a Mac over a local connection, without the internet.

The Mac acts as an AirPlay screen. The iPhone needs no app, and connecting changes nothing on its display:
its own clock, battery and signal stay, and the Mac shows the same.

## Mirror an iPhone

    brew install libplist openssl@3    # once
    ./run.zsh                          # or: make run

1. Turn on Wi-Fi on both devices. They don't have to share a network.
2. On the iPhone, open Control Center, tap Screen Mirroring and choose LocalMirror.
3. The first time, enter the code the Mac shows.

The window takes the iPhone's shape, turns when the iPhone turns, and plays its sound. LocalMirror only
receives: you control the iPhone by touching it, and you start and stop mirroring there. Some video apps
show a black picture because of copy protection.

- **No internet.** The picture goes from device to device over Wi-Fi, through a shared network or directly.
- **No cable.** Over a cable, macOS makes the iPhone show 9:41 and a full battery, and only Apple's own
  software may turn that off. So LocalMirror doesn't use one.
- **Only your iPhone.** A new iPhone needs the code. Known iPhones are listed in
  `~/Library/Application Support/LocalMirror/airplay.json`. Delete it to make every iPhone ask again.

AirPlay isn't a public standard. The receiving part comes from UxPlay, so an iOS update could break it.

This needs an Apple silicon Mac with macOS 26, Apple's Command Line Tools and Homebrew.

## LocalMirror's own wireless link, unfinished

This needs an iPhone app and shows no video yet. Mirroring doesn't use it. Open it from the Mac app's
Window menu, under Wireless Pairing.

- **Direct Wi-Fi.** The devices talk radio to radio, the way AirDrop does. Wi-Fi must be on for both,
  but neither has to join a network. If they share a network, the system may use that instead.
- **Not Bluetooth.** An iPhone app can only send its own data over Bluetooth Low Energy, which is too
  slow for live video.
- **Never cellular.** The connection refuses the cellular interface, so it uses no data plan.
- **Encrypted.** The Mac shows a QR code holding a random 256-bit key. Only an iPhone that scanned it
  can connect. "New Pairing Code" on the Mac locks out the old one.

To install the iPhone app:

1. Install Xcode from the App Store and open it once, so it can add iOS support.
2. Open `LocalMirror.xcodeproj` and select the LocalMirror target, then Signing & Capabilities.
   Choose your team. A free Apple Account works.
3. Connect the iPhone by cable, choose it at the top of the window and press Run. The iPhone will ask
   you to turn on Developer Mode, and possibly to trust the developer, in Settings.
4. Open Wireless Pairing on the Mac and point the iPhone's Camera at the code.

To prove the link is direct, disconnect both devices from their Wi-Fi network but leave Wi-Fi on. Both
apps should still connect and show "Direct Wi-Fi".

## Test

    make -j6 test        # AirPlay and the wireless link, on this Mac only
    make lint
    make check-iphone    # type-checks the iPhone code against the Mac SDK
    build/fake-phone     # stands in for the iPhone while Wireless Pairing is open

## Layout

| Folder | Contents |
| --- | --- |
| `MacApp` | Mac app: the AirPlay receiver, the mirror window and the wireless pairing window |
| `Vendor` | UxPlay's AirPlay library, unmodified |
| `Shared` | Wireless pairing, encryption, messages and connection handling, used by both apps |
| `iPhoneApp` | iPhone app for the wireless connection. Finds the Mac and connects |
| `Tests` | Test programs and the fake phone |
| `toolchain` | Workaround for a faulty Command Line Tools install, applied only to this project's builds |

## License

GPL-3.0, because LocalMirror includes UxPlay's AirPlay library. See `LICENSE`, and `Vendor/README.md` for
where that library comes from and the unclear legal status of its FairPlay part.
