"""cut.py FOLDER WIDTH HEIGHT OUTPUT : puts the shots, the recorded play and the music together. film.sh calls it.

With `sound` as WIDTH it makes only FOLDER/sound.wav, which takes a second, to try volumes.
"""
import re
import subprocess
import sys

folder, width = sys.argv[1], sys.argv[2]
FPS = 60
BAR = 4 * 60 / 116          # the music has 116 beats a minute, and every cut falls on a bar
BEAT = BAR / 4
MUSIC_VOLUME = 1.15

# (source, length in bars, second at which a piece of recorded play begins, volume of its effects)
# A volume can be an ffmpeg expression of the time `t` in the clip.
CUTS = [
    ('hook', 2, None, '0.5'),
    ('thousand', 1.5, None, '0.3'), ('tens', 2, None, '0.3'), ('hundreds', 2, None, '0.3'), ('million', 2, None, '0.3'), ('millions', 3.5, None, '0.3'),
    # One beat of silence, then the blow.
    ('hero', 3, None, f'if(lt(t,{1.25 * BAR:.4f}),0.22,if(lt(t,{1.5 * BAR:.4f}),0.03,0.8*exp(-0.35*(t-{1.5 * BAR:.4f}))))'),
    ('meteor', 1, None, '0.36'), ('wave', 1.5, None, '0.4'),
    ('play4', 1, 8.0, '0.3'),
    ('hole', 1.5, None, '0.32'), ('islands', 1.5, None, '0.36'), ('climb', 2, None, '0.32'),
    ('play4', 1, 27.0, '0.3'),
    ('ball', 1, None, '0.32'), ('titan', 1, None, '0.32'),
    ('end', 3.5, None, f'0.5*max(0,1-t/{0.5 * BAR:.4f})'),       # the fight must not be heard behind the title
    ('last', 1.5, None, '0.5'),
]


def sound_lead(name):
    """Seconds from the start of the game's sound track to the first recorded picture."""
    start = float(re.search(r'START ([\d.]+)', open(f'{folder}/{name}.txt').read())[1])
    first = float(re.search(r'FIRST ([\d.]+)', open(f'{folder}/{name.replace("play", "record")}.txt').read())[1])
    return first - start


def frames_of_cuts():
    """The length of each clip in frames, rounded so that the cuts do not drift away from the music."""
    bar, lengths = 0, []
    for _, bars, _, _ in CUTS:
        lengths.append(round((bar + bars) * BAR * FPS) - round(bar * BAR * FPS))
        bar += bars
    return lengths


def ffmpeg(inputs, graph, *options):
    subprocess.run(['ffmpeg', '-v', 'error', '-y', *inputs, '-filter_complex', ';'.join(graph), *options], check=True)


lengths = frames_of_cuts()
count, total = len(CUTS), sum(lengths) / FPS

inputs, graph = [], []
for index, ((name, _, begin, volume), frames) in enumerate(zip(CUTS, lengths)):
    seconds = frames / FPS
    if begin is not None:
        inputs += ['-ss', str(begin + sound_lead(name)), '-t', str(seconds + 1)]
    inputs += ['-i', f'{folder}/{name}.wav']
    graph.append(f"[{index}:a]asetpts=PTS-STARTPTS,volume='{volume}':eval=frame,aresample=48000,apad,atrim=end={seconds:.6f},"
                 f'afade=t=in:d=0.02,afade=t=out:st={seconds - 0.08:.6f}:d=0.08[a{index}]')
inputs += ['-i', f'{folder}/score.wav']
graph.append(''.join(f'[a{index}]' for index in range(count)) + f'concat=n={count}:v=0:a=1[effects]')
graph.append(f'[{count}:a]aresample=48000,volume={MUSIC_VOLUME}[music]')
graph.append(f'[effects][music]amix=inputs=2:normalize=0:duration=longest,alimiter=limit=0.8:level=0,atrim=end={total:.6f}[sound]')
ffmpeg(inputs, graph, '-map', '[sound]', f'{folder}/sound.wav')
if width == 'sound':
    sys.exit()

height, output = sys.argv[3], sys.argv[4]
inputs, graph = [], []
for index, ((name, _, begin, _), frames) in enumerate(zip(CUTS, lengths)):
    if begin is not None:
        inputs += ['-ss', str(begin), '-t', str(frames / FPS + 1)]
    inputs += ['-i', f'{folder}/{name}.mov']
    # A clip that is a frame or two short holds its last picture, so that the cuts stay on the music.
    graph.append(f'[{index}:v]setpts=PTS-STARTPTS,fps={FPS},tpad=stop_mode=clone:stop=30,trim=end_frame={frames},'
                 f'scale={width}:{height},format=yuv420p,setsar=1[v{index}]')
graph.append(''.join(f'[v{index}]' for index in range(count)) + f'concat=n={count}:v=1:a=0,setpts=N/{FPS}/TB[picture]')
inputs += ['-i', f'{folder}/sound.wav']
ffmpeg(inputs, graph, '-map', '[picture]', '-map', f'{count}:a', '-fps_mode', 'passthrough',
       '-c:v', 'libx264', '-preset', 'medium', '-crf', '18', '-maxrate', '24M', '-bufsize', '48M',
       '-color_primaries', 'bt709', '-color_trc', 'bt709', '-colorspace', 'bt709',
       '-c:a', 'aac', '-b:a', '256k', '-movflags', '+faststart', output)
print(f'{output}: {total:.1f} s')
