# Game Button

![Game Button](docs/screenshot.png)

Mac menu bar button that pauses heavy apps while you game, then wakes them up right where they left off.

- Open the app or left click its menu bar button to turn Game Mode on or off. Right click shows what is paused.
- Paused apps freeze in place. Windows, tabs and unsaved work stay, and macOS hands their memory to the game.
- It pauses third party apps using 100 MB or more. Apple's own apps, games, game launchers and anything on your keep running list are never paused.
- Settings: `~/Library/Application Support/Game Button/settings.txt`. One app name per line. Changes count on the next click.
- See what it would pause, without pausing anything: `~/Applications/"Game Button.app"/Contents/MacOS/GameButton --list`

## Install

    git clone https://github.com/Gitandmaybehub/game-button-mac.git
    cd game-button-mac
    ./build.sh

Needs the Xcode command line tools (`xcode-select --install`).

## License

MIT
