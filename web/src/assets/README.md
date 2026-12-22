# 仙林校区主题素材

登录页和课表概览共用 [日景](xianlin.webp) 与 [夜景](xianlin-night.webp)，在主题切换时通过 CSS 更换背景。两幅图由内置 imagegen 工具生成，以 WebP 格式保存在本地。画面是艺术化的校园插画，建筑比例和光影经过处理。

建筑与广场布局参考南京财经大学基建处的[仙林校区鸟瞰图](https://jjc.nufe.edu.cn/info/1005/1018.htm)和[图书馆照片](https://jjc.nufe.edu.cn/info/1005/1019.htm)。图书馆正前方的水池沿中轴线嵌在宽台阶中间。调整裁切时请保留球形建筑、水池和两侧台阶。

标题用 [Ma Shan Zheng](https://github.com/google/fonts/tree/main/ofl/mashanzheng) 的本地 WOFF2 子集，仅包含“南财课表”四字。[SIL Open Font License 1.1](../../public/MaShanZheng-OFL.txt) 随构建产物一同发布。纸飞机由 Login.tsx 中的 SVG 绘制。

## 日景修订提示词

以日景初稿和实景参考图作为输入。

```text
Use case: illustration-story. Edit the first image, a sunny 16:10 painted illustration of the Xianlin campus library at Nanjing University of Finance and Economics. Preserve the gorgeous gouache illustration, brightness, colors, the top 70% of the image, the SIZE AND EXACT POSITION of the sphere and wings, big open sky, trees and bicycle. The second and third images are references for architecture and plaza layout only. Correct the foreground architecture in the bottom third.
The library fronts a large DRY PAVED PLAZA. Completely REMOVE the wide lake that currently runs across the full width of the artwork. Most of that space is actually warm light sandstone paving with soft leaf shadows. There should be a NARROW straight stepped rectangular water channel inset IN THE MIDDLE BETWEEN TWO WIDE FLIGHTS OF STONE STEPS leading up to the plaza. See the center axis of the aerial photo for the long thin recessed channel. It runs in perspective away from the viewer ONLY on the exact axis of the library sphere, centered at x=31% of the image width. Keep the water channel quite narrow, about one tenth of the full canvas width, with low stone edges and small glints of azure water. It is flanked directly on both left AND right by broad matching stone stairs cut into the plaza, the steps rise towards the building. No water anywhere else. Plenty of dry, open paved ground all the way to the building. Manicured green bushes lining the outer edges, a few white globe lampposts. Keep the glass orb at x=31% as in image 1. No text, humans or signs. Full bleed.
```

## 夜景提示词

以修订后的日景为输入，保持主体位置一致。

```text
Use case: lighting-weather. Create the night edition of this illustration for a dark mode. Change ONLY lighting/time of day. Everything in the exact same position, same 16:10 framing, library, staircase with narrow water channel recessed in the middle between the flights of steps, bicycle, plaza, tree, vegetation and illustration style unchanged. A warm evening in blue hour, rich deep indigo blue sky with subtle tiny star specks, no moon, luminous warm softly glowing windows in the library wings, the sphere glowing soft golden light inside at its base and dark rich teal glass on top, warm small lamp globes lighting the stairs and shrubs, deep cool blue and teal night shadows. Keep the area above the building very clean, uncluttered dark blue and empty for white typography to be placed later. No letters or text. No lake, no people.
```
