# Contributing

Thank you for helping! This driver is built and tested by a very small team, so testers and code are both welcome.

## Testing (most helpful right now)
1. Check that your GPU is Tiger Lake Iris Xe (`8086:9a49`) and keep a way back: an OpenCore entry or USB EFI without the IrisXe kexts.
2. Download the newest **IrisXe-x.y.z** artifact from the Actions tab (a build of `main`), unzip it, run `bash install-all.sh`, allow it in Privacy & Security, restart.
3. Run the test script the issue asks for (for example `sudo bash irisxe-fulltest.sh`). Each one writes a zip.
4. Open an issue with: laptop model, panel (resolution and refresh), macOS version, OpenCore version, the zip, and what you saw.

Wanted most: panels other than 2560×1600 60 Hz (high refresh, OLED, 4K), HDMI/USB-C screens, macOS Tahoe, sleep/wake over several cycles.

## Code
- Read `ROADMAP.md` first; pick an item or say in an issue what you'd like to work on.
- One risky change per pull request, behind a boot-arg or sysctl until it's tested.
- Version numbers: `Makefile` (`VERSION ?=`) and the README only; CI reads the version from the Makefile.
- Builds are started by hand: the maintainer builds a pull request before merging it; a build that fails is not merged.
- Never commit personal files (`config.plist`, serial numbers, logs with private data).

## License of your contribution
This project uses the [PolyForm Noncommercial License 1.0.0](LICENSE). By sending a pull request, you agree that your code is under the same license as this project, and that the maintainer may also give it to others under other terms.

## Using Claude (or another AI assistant)
`CLAUDE.md` in the repository explains the project, its rules and how tests work, so Claude Code can start from the same context. Please still test what it writes on real hardware and attach the test zip to your pull request.
