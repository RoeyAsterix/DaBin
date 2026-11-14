# reMarkable format compatibility fixtures

These public binary pages are from [Rick Lupton's rmscene](https://github.com/ricklupton/rmscene), pinned to commit `d7d86ca3a8ca4965d911886a1660bc8acf654c1a`, under `tests/data/`. The included `LICENSE` preserves the MIT license and Copyright (c) 2023 Rick Lupton. `manifest.json` records each exact SHA-256. They are test inputs, excluded from the shipped application.

Expected direct handwriting support:

| File | Visible strokes | Points |
| --- | ---: | ---: |
| Lines_v2.rm | 10 | 469 |
| Lines_v2_updated.rm | 10 | 469 |
| More_color_highlight_shader_v3.15.4.2.rm | 23 | 753 |

`Normal_A_stroke_2_layers_v3.3.2.rm` includes typed text and `Color_and_tool_v3.14.4.rm` includes glyph highlights. DaBin currently rejects those pages with an explicit PDF-export instruction. They must never pass as empty or incomplete notebooks.

The initial generated-only fixtures missed the actual root identity `(0, 1)` by using `(1, 1)`. These independently produced pages guard that correction, actual layer/group traversal, current point encodings, color data, paper size, and deleted-stroke behavior.
