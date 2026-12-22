# RATTLED

**How many rats can one MacBook handle?** You are one small light, and up to 10 million rats are coming for you.

### [Download for Mac](https://github.com/xymoxy/rattled/releases/latest/download/RATTLED.zip)

Free. For Macs with Apple silicon (M1 or later) and macOS 15 or later. Nothing else to install.

<a href="https://github.com/xymoxy/rattled/releases/latest/download/RATTLED-trailer.mp4"><img src="docs/hero.gif" alt="RATTLED: watch the trailer" width="100%"></a>

[Watch the full trailer](https://github.com/xymoxy/rattled/releases/latest/download/RATTLED-trailer.mp4) (67 seconds, with sound)

## Opening it for the first time

1. Unzip the file and move `RATTLED.app` to your Applications folder.
2. Open it. macOS says that it can't check the app, because it is not notarized by Apple. Click **Done**.
3. Go to **System Settings > Privacy & Security**, scroll down, and click **Open Anyway**.

You only do this once.

## How to play

Stay alive. The hero attacks alone, and you choose where to run and which powers to take when you level up.

| Key | |
|---|---|
| Enter | Start the usual game |
| 1, 2, 3, 4 | Start with 10,000, 100,000, 1 million or 10 million rats |
| W A S D | Run |
| Shift | Dash, or hold it to fly |
| Space | Burst |
| Mouse drag, Q, E | Look around |
| Scroll | Zoom |
| F | Full screen |
| M | Sound on or off |
| Esc | Pause |

10 million is the heavy one. If it is slow on your Mac, start with 100,000.

## What happens in it

| | |
|---|---|
| ![Ten million rats on the plain](docs/swarm.jpg) | ![Rats carried off inside a wave](docs/wave.jpg) |
| ![A black hole swallows the swarm](docs/hole.gif) | ![Rats climb on each other to reach the flying hero](docs/climb.gif) |

- **The world falls apart around you.** Fire rains, floods come, the sky tears open into a black hole, and the ground breaks into islands that rise with the rats still on them.
- **You throw the waves.** They pick the rats up and carry them away.
- **You can't just fly away.** The rats climb on each other to reach you.
- **They burn, freeze, bleed and get shocked,** and fall off edges.

## How it is made

RATTLED is a tech demo written in [Rattle](https://github.com/anthropics/rattle), Anthropic's Rust-like language for formally verified software. It is here to see how far the language can go on something that it wasn't made for.

- **No game engine and no asset files.** Under 9,000 lines of Rattle talk straight to macOS, and about 1,700 lines of Metal shaders draw the picture. The rats, the scenery, the music and the sounds are all made in code. The icon is a picture from the game.
- **Physics in Rattle.** That covers the swarm, the climbing, the waves, the debris and the breaking ground.
- **The whole app is under 6 MB.**

| On an M5 MacBook Pro, 16 GB | 10,000 rats | 100,000 | 1 million | 10 million |
|---|---|---|---|---|
| Average FPS (the limit is 60) | 60.0 | 59.9 | 60.0 | 60.0 |
| FPS in the slowest 1% of frames | 59 | 52 | 58 | 56 |
| Most memory used | 692 MB | 949 MB | 1190 MB | 1805 MB |

The picture is drawn below full resolution to hold that speed, and scaled up. The rats near you are simulated one by one, and the far ones more simply. [PERFORMANCE.md](PERFORMANCE.md) has all the numbers. It has only been tested on this one Mac.

The game itself is not formally proved: it is built with the compiler's `--unproved` option.

## Building it yourself

You only need this to change the game. It takes the Xcode command line tools, and `setup.sh` downloads 44 MB.

```bash
git clone https://github.com/xymoxy/rattled.git
cd rattled
./setup.sh
./app.sh
```

`setup.sh` downloads the Rattle compiler for Apple silicon, built from [xymoxy/rattle](https://github.com/xymoxy/rattle), and `app.sh` makes `RATTLED.app`. `report.sh` measures the speed on your Mac, and `film.sh` makes the trailer (it needs ffmpeg).

## License

[Apache License 2.0](LICENSE). RATTLED is an unofficial fan project, and is not affiliated with or endorsed by Anthropic.
