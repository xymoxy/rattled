# RATTLED: speed and memory

Machine: Apple M5, 16 GB. Window: 2542x1590 pixels.
The game played each crowd through all six stages by itself. The picture is tied to a 60 Hz screen, so it never goes above 60 FPS.

| | 10,000 | 100,000 | 1 million | 10 million |
|---|---|---|---|---|
| Average FPS | 60.0 | 59.9 | 60.0 | 60.0 |
| FPS in the slowest 1% of frames | 59 | 52 | 58 | 56 |
| CPU per frame | 9.6 ms | 7.8 ms | 11.8 ms | 12.1 ms |
| GPU per frame | 11.8 ms | 11.9 ms | 12.1 ms | 12.8 ms |
| RAM at the end | 659 MB | 651 MB | 961 MB | 1370 MB |
| RAM at most | 692 MB | 949 MB | 1190 MB | 1805 MB |
| Draw list of the far swarm | 0 MB | 29 MB | 305 MB | 305 MB |
| Cores in use, of 10 | 0.8 | 2.6 | 5.1 | 5.3 |
| Drawing scale (1 = full resolution) | 0.79 | 0.72 | 0.68 | 0.58 |
| Triangles per frame | 3.4 million | 4.3 million | 5.3 million | 6.0 million |
| Rats drawn per frame | 2,169 | 25,052 | 136,018 | 543,092 |

- A rat takes 24 bytes of memory, so 10 million take 229 MB.
- At 10 million the CPU moves 625,500 rats in each frame, so each one has its turn every 16 frames. The GPU fills in the movement between.
- The picture is drawn at a lower resolution when the GPU has too much to do, and scaled up.
- Only rats in view are drawn. Beyond 420 m, where one is smaller than a pixel, some are left out and the rest are drawn a little larger.
- The rats near you have the full model, push each other and die one by one. Those farther away have a simple model, and the farthest are points. Waves, explosions and the black hole move them all.
