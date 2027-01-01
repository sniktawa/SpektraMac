# SpektraMac user guide

SpektraMac simulates colour film the way it happens in a darkroom. Your photo is the light that reaches the
film in the camera; the film is exposed and developed into a negative (or a slide); the negative is printed on
paper with an enlarger; and the print is scanned for your screen. Each step uses the film's and the paper's own
measured data, from [Spektrafilm](https://github.com/andreavolpato/spektrafilm), so the colours, contrast, grain and
glow come from how those materials behave rather than from a filter.

- [Getting started](#getting-started)
- [The window](#the-window)
- [Cropping and straightening](#cropping-and-straightening)
- [Camera](#camera)
- [Film](#film)
- [Print](#print)
- [Saving](#saving)
- [Presets and film defaults](#presets-and-film-defaults)
- [Exporting a LUT](#exporting-a-lut)
- [Keyboard shortcuts](#keyboard-shortcuts)
- [Films and papers](#films-and-papers)

## Getting started

1. Open a photo with **File › Open…** (⌘O), the **Open…** button, or by dropping it on the window or on SpektraMac's
   Dock icon. In Finder, **Open With › SpektraMac** opens it too. The photos and folders you've opened are in **File ›
   Open Recent** and the Dock icon's menu. SpektraMac opens anything your Mac can: camera RAW, HEIC, JPEG, TIFF, PNG
   and more, up to 16,384 pixels on a side (the most the graphics processor takes). A larger photo, such as a stitched
   panorama, is refused with a message saying so. A spinner shows while the first photo opens: a RAW file takes a few
   seconds.
2. Choose a film in the **Film** tab, and a paper in the **Print** tab.
3. Adjust what you like, then **File › Save…** (⌘S).

A RAW file is developed linearly, as Spektrafilm does: no added contrast, curve or tone mapping, and the camera's
white balance, so the film gets the light the sensor recorded. A new photo opens with the same settings as the last
one, exposed the same way (see [Exposure](#exposure)), and SpektraMac starts with the settings it had when you quit.

**SpektraMac's folder.** The Open and Save panels start in **Pictures › SpektraMac**, a folder SpektraMac makes for
itself. Nothing is copied into it: photos open from wherever they are, and you can save anywhere.

**Several photos, or a folder.** **File › Open…** and a drop on the window take several photos at once, or a folder,
which opens the photos directly in it (not those in its folders). So does **Open With › SpektraMac** in Finder, for
several photos selected. They're in order of when they were taken, the newest first, until you choose another
order, and the first one opens; a folder opens on the photo of it you had open last. The others are in a strip of
thumbnails in the toolbar, between Print | Film and the buttons, with the open photo ringed:

- **Go to another photo:** click its thumbnail, press ← or → with the photo selected, or choose **View › Previous
  Photo** (⌘[) or **Next Photo** (⌘]). On a keyboard with no bracket keys, the menu shows the keys macOS gives them
  instead, such as ⌘Ö and ⌘Ä on a Swedish one.
- **Put them in another order:** choose one in **View › Sort By**: by name, as Finder sorts names, by when they
  were taken, or by the date they were added to the folder, modified or created. By a date, the newest come first;
  photos that don't say when they were taken come last, by name. SpektraMac keeps the order you choose for every
  folder: macOS doesn't tell it the one a folder has in Finder.
- **See the thumbnails larger:** point at the strip, and those near the pointer grow, down over the photo. The
  window's title names the photo under the pointer, with its place among them, such as 26 of 121.
- **Hide the strip:** choose **View › Show Thumbnails**, and again to show it. SpektraMac keeps the choice for the
  next launch. A window too narrow for the strip leaves it out: the keys and the View menu still go through the
  photos.

A photo you change keeps its own settings, exposure and crop: go back to it and it's as you left it, after quitting
SpektraMac too. SpektraMac knows a photo by what its file holds, so it's found again when moved, renamed or copied,
and a file changed in another app counts as a new photo. Your photos themselves are never changed: the edits are kept
in SpektraMac's own storage. A photo you've only looked at takes the settings of the photo you came from each time it
opens, as shot and uncropped. Opening other photos replaces the ones in the strip. **File › Open Recent** lists the
photos and folders you opened by name, not the photos in a folder. In crop mode the strip is hidden, and while a photo
saves it's greyed out.

## The window

![The SpektraMac window](images/screenshot.webp)

**The photo.** It fits the window to start with.

- **Zoom:** scroll, or pinch on a trackpad, to zoom around the pointer, up to 4 screen points per pixel; or **View ›
  Zoom In** (⌘+) and **Zoom Out** (⌘−). Zoomed in, SpektraMac renders the photo at full resolution.
- **Move:** drag the photo.
- **Compare:** click the photo, or choose **View › Show Original** (M), to see the original in its place, at the same
  zoom; do it again to see the film. While the original shows, the window's subtitle reads "Original" and the
  settings are greyed out. The original is the photo as macOS shows it, as in Preview.
- **Fit:** double-click, or **View › Zoom to Fit** (⌘0), to fit the photo again.

**Show: Print | Film** (the centre of the toolbar).

Or **View › Print** (⌘1) and **View › Film** (⌘2).

- **Print** shows the negative printed on the paper: the finished photo.
- **Film** shows the developed film itself, as a scanner sees it: the orange negative, or a slide. A slide can only
  be shown as film, because the papers are made for negatives, so with a slide film chosen the switch is greyed out
  on Film.

**The settings** are on the right. Show or hide them with **View › Hide Inspector** (⌃⌘I).
They're in three tabs that follow the light: **Camera**, **Film** and **Print** (**View › Camera Settings** ⌥⌘1,
**Film Settings** ⌥⌘2, **Print Settings** ⌥⌘3).

- **Groups:** each tab is made of groups. Click a group's title to fold it.
- **Reset:** ↩ returns the group to the film's defaults.
- **On and off:** effects that can be turned off have a circle; a check means on.
- **Options:** the rarer settings are under **Options**.

**Sliders.** A slider shows its name and value. Drag anywhere along it to change the value: the drag moves the value
from where it is, and the slider's whole width covers its whole range. The filled part runs from the neutral value.
With Full Keyboard Access, ← and → step the value.

**Strips.** Some settings are a strip of small frames of your photo across the setting's range. Click or drag on the
strip to set the value where you point. The white line marks the current value.

**Menus.** In the Film, Paper and diffusion filter menus, the photo shows whichever item the pointer is on, so you can
look through films before choosing one. Closing the menu without choosing puts the photo back.

**VoiceOver and Increase Contrast.** VoiceOver reads each group's name and whether it's open, and each slider's and
strip's value with its unit. It describes the photo and the tone graph, each as one item. On the Exposure strip,
VoiceOver's actions (VO-Command-Space) go to each metering mark, as a click on its dot does. With **Increase Contrast** (System Settings ›
Accessibility › Display), the sliders' fill and value line are stronger.

**Undo.** **Edit › Undo** (⌘Z) takes back the last change to the settings, and **Edit › Redo** (⇧⌘Z) makes it again. A
whole drag of a slider, strip or the tone graph is one step, as is a choice from a menu, a group's ↩, an opened preset
and Restore Factory Defaults (which also brings the film's saved defaults back). The settings but the exposure carry
over from photo to photo; what you can undo doesn't: opening a photo starts afresh, so Undo only takes back changes to
the photo that's open.

**Speed.** While you drag a slider, the photo shows a quick preview without grain or blurs (about 20 ms on an M1
Pro). When you let go, the finished look renders at the size of the window. Renders already made come back at once,
for example when a slider returns to an earlier value.

**Status and Log.** The window's subtitle says what SpektraMac is doing, and the photo's size when it's idle.
**Window › Log** (⌥⌘L) opens a window listing what was opened, rendered and saved, with timings, and any errors: the
last 1,000 entries. The Console app keeps them all (search for SpektraMac). Above the list, a graph shows how hard
SpektraMac works the Mac each second over the last minute, while the window is open: **CPU**, its processor time
as a share of all the cores, and **GPU**, the time its film simulation takes on the graphics processor. (The GPU
line leaves out the last step of drawing a render to the screen or a file, and macOS gives no figure for one app's
whole GPU use.) When something you asked for fails (opening a
photo, saving, exporting a LUT, a preset), an alert says what and why.

## Cropping and straightening

The toolbar's **Crop** button, or **Image › Crop** (⌘K, or C), starts crop mode. All of the original shows, fitted to
the window, with a frame around the part to keep and the rest dimmed. The window's subtitle reads "Cropping", and the
settings are greyed out meanwhile.

![Crop mode: an upright 4:5 frame on the photo, the rest dimmed, with a straightening tape at each side](images/cropping.webp)

**The frame.** Its size in pixels shows at its top left.

- **Resize:** drag a corner or an edge.
- **Move:** drag inside it.
- **Move Frame | Move Photo** (under the photo): what a drag inside the frame moves. With **Move Photo** the photo
  moves under the frame, which stays where it is, and scrolling or pinching zooms the photo under it.

**Shape** (under the photo). The frame keeps the shape you choose as you resize it, upright if it's upright.

- **As Shot** is the photo's own shape, and **3:2**, **4:5** and **1:1** are those.
- **Custom** is any shape. To give it a ratio, type one over it, such as 16:10 (the colon types itself), and press
  Return. Empty it and press Return to free the frame again.

Until you move or resize the frame, a shape takes the most of the photo it can. After that, it takes the most of
your frame, as it does from the start on a photo that's already cropped. Crop mode starts with the shape you last
kept.

**Turning.** The button beside Crop, or **Image › Rotate Left** (⌘L) and **Rotate Right** (⌘R), turns the photo a
quarter. The Image menu turns it outside crop mode too.

**Straightening.** The tapes at the photo's sides turn it up to 45° either way, in tenths of a degree. The frame
keeps its shape, and shrinks where it would reach past the photo's edge. It grows back as the photo turns back,
until you move or resize it. A fine grid shows while the photo turns.

- **Drag** a tape up or down, or scroll over it.
- **Double-click** a tape for 0°.
- **Type** an angle: click the yellow angle, type, and press Return.
- **The dot** beside a tape marks the angle that levels the horizon Apple's Vision finds in the photo. Click it to
  straighten the photo there. As a drag passes it, the trackpad clicks. A photo with no horizon has no dot.

**Finishing.**

- **Done** (the Crop button, once something has changed) keeps the crop.
- **Reset** marks all of the photo again, unturned and unstraightened. You stay in crop mode: Done keeps that, or
  mark another crop.
- **Cancel** (Esc) leaves the photo as it was.

A crop you keep is one step to undo. The photo is saved, shared and copied as cropped. The crop is the
photo's own: the next photo opens whole, and a preset or a film's defaults holds none.

**VoiceOver.** In crop mode VoiceOver finds each edge of the frame as a slider, in pixels from its side of the photo;
the left tape as a **Straighten** slider, a degree a step, with an action for the horizon; and the angle and Custom's
ratio as fields.

## Camera

### Exposure

How much light reaches the film, in stops (EV) over the exposure as shot. Every photo opens at 0, as shot, and
choosing a film, opening a preset or Restore Factory Defaults leaves the exposure as it is. The strip shows the photo from 4 stops under to 8
stops over.

The dots under the strip are **metering marks**: the exposure each way of metering gives this photo. Point at a dot
and a bubble opens under it with the mark's symbol, its name and what it meters, and the area it meters is tinted
pink. Click the dot to put the exposure there. A dot is in the accent colour while the exposure is on it.
Apple's Vision finds the faces, people and objects when the photo opens.

Marks that read the same, or so nearly that their dots would almost touch, share one dot, at the middle of their
readings (their mean). Its bubble lists each of them. When As shot is one of them, the dot is on As shot instead, so a
photo opens with the exposure on its dot.

Dragging the strip doesn't stop at the dots. As a drag passes a dot, the trackpad clicks, once for a dot marks share.

![The Exposure strip held at the Objects mark: the rocket and its tower are tinted pink](images/metering.webp)

| Mark | Meters |
|---|---|
| As shot | The exposure the camera chose. |
| Centre-weighted | The whole frame, the centre counting most, as Spektrafilm and a film camera do. |
| Objects | What stands out in the frame. |
| People | The people in the frame, so a bright sky or background can't darken them. |
| Faces | The faces in the frame. |

A mark the photo has no reading for, such as Faces in a photo without faces, has no dot.

**Options:**

- **Exposure** sets the same value with a slider.
- **Highlight boost** (0–10 EV, off at 0) raises the brightest highlights before they reach the film, rebuilding
  light the camera clipped, so bright lights glow more.

### Lens diffusion

A diffusion filter on the camera's lens. It scatters some of the scene's light before it reaches the film, so bright
areas glow into the darker ones around them, as in the halos around lamps. Off by default.

- **Filter:**
  - **Glimmerglass** keeps detail and glows faintly.
  - **Black Pro-Mist** gives a tight, punchy halo.
  - **Pro-Mist** gives a broader pastel haze.
  - **CineBloom** gives a wide glow that lifts the whole frame.
- **Strength:** the filter's grade, as filters are sold, from 1/8 to 2. Stronger spreads more light into the glow.
- **Options:**
  - **Size** sets how far the glow reaches, as a multiple of the filter's own.
  - **Warmth** makes the glow warmer at its rim and cooler at its centre, or the reverse below 0.

## Film

### Film

The film stock (see [Films and papers](#films-and-papers)). Choosing a film also does the following:

- **Paper:** switches to the paper the film is made for, if it has one.
- **Show:** switches to **Film** for a slide, and to **Print** for a negative.
- **Development:** goes back to the film's standard time (see below).
- **Saved defaults:** if you've saved defaults for the film (see
  [Presets and film defaults](#presets-and-film-defaults)), every setting becomes those defaults.

Otherwise the settings stay as they are.

### Development

Under Kodak Double-X, how long the film is developed for: 4, 5, 6.5 (the standard), 9 or 12 minutes, the times its
curves were measured at. Longer gives a more contrasty negative, as in a darkroom. Colour films, and Tri-X Reversal,
are developed one way, and have no such setting.

The row shows the time. Click it to show a segmented picker with a segment for each time, a dot under the standard
one, and click it again to hide the picker. The Film and Print tabs each keep their picker shown or hidden while the
window is open, so comparing the two times doesn't mean opening both again.

<table>
  <tr>
    <td align="center"><img src="images/looks/artemis-portra-400.webp" alt=""><br>Kodak Portra 400</td>
    <td align="center"><img src="images/looks/artemis-velvia-100.webp" alt=""><br>Fujifilm Velvia 100</td>
    <td align="center"><img src="images/looks/artemis-kodachrome-64.webp" alt=""><br>Kodachrome 64</td>
  </tr>
</table>

### Halation

A red glow around bright lights (a grey one on black-and-white film). Light passes through the film, bounces off its
base and comes back into the emulsion. How much depends on the film's antihalation layer, which absorbs most of it:
strong in films such as Portra, weaker in films such as Gold 200. On by default.

- **Strength:** the glow, as a multiple of the film's own.
- **Options:**
  - **Size:** how far the glow reaches.
  - **Scatter:** light spreading inside the emulsion, which softens fine detail.
  - **Scatter size:** how far that light spreads.

### Couplers

In colour film, chemicals released as each colour layer develops hold back development, in the other layers and
nearby in the same one. This gives film its colour separation and the crisp edges in fine detail. On by default.

- **Saturation** (strip, 0–1.5): how strongly each layer holds back the others. More gives purer colours.
- **Options:**
  - **Saturation:** the same, as a slider.
  - **Edge contrast** (0–1.5): how strongly each layer holds back its own development nearby. More gives crisper
    edges in fine detail. The overall contrast stays the film's.

A black-and-white film has one layer, so it has no Saturation, only **Edge contrast**.

### Grain

Grain from the film's silver halide particles. On by default.

- **Size:** the area of one particle, in µm². About 0.1 µm² is like ISO 100 film, and 0.4 µm² like ISO 400.
- **Options:**
  - **Softness:** a blur over the grain, in pixels of the render.

## Print

The Print tab applies when the toolbar shows **Print**. With **Film** showing, it's greyed out, with a note why.

### Paper

The paper the negative is printed on, or a print film for motion picture negatives (see
[Films and papers](#films-and-papers)). Any film prints on any of them: a black-and-white negative on a colour
paper takes a tint from the enlarger's filters, and a colour negative on the black-and-white print film prints grey.

### Development

Under Kodak Print Film 2302, the black-and-white print film, how long it's developed for, set as the film's is:
2, 3.5, 5 (the standard), 7 or 9 minutes. Longer gives a more contrasty print. Choosing another paper goes back to
the standard time.

### Contrast

The **tone graph** shows how the photo's tones print.

- **Histogram:** across the bottom, how much of the photo is at each tone, from 6 stops under mid-grey to 6 over.
- **Curve:** how bright each tone prints, from the film through the paper.
- **Curve menu:** shows the neutral curve, or each colour's with the other two faint. The black-and-white print
  film has one curve, and no menu.

![The tone graph](images/tone-graph.webp)

Drag on the graph to change the print:

- **The middle point, sideways:** the print exposure. Right gives a darker print, left a lighter one.
- **The side points, up or down:** the contrast of the shadows and of the highlights.
- **The curve anywhere else, up or down:** the overall contrast, turning about the middle point.

**Options:**

- **Contrast** (0.1–3): the paper's contrast around mid-grey. Lower brings a bright sky and dark faces closer.
- **Highlight contrast:** the light tones alone. Lower keeps more detail in a bright sky.
- **Shadow contrast:** the dark tones alone. Lower opens up faces in shadow.

### Enlarger

- **Print exposure** (strip, 0–2): the enlarger's exposure time, relative to the one that prints a mid-grey neutral.
  More is darker, as on paper.
- **Options:**
  - **Y filter shift** and **M filter shift** (−100 to 100 CC): the enlarger's yellow and magenta filters, in Kodak
    colour-correction units, away from the neutral filtration for this film and paper. Not shown for a
    black-and-white film on the black-and-white print film, which has no colour to balance.
  - **Preflash** (0–0.05): a flash of plain light on the paper before the print, so light tones such as a bright sky
    gain some tone. It darkens the whole print, so lower the print exposure to bring the mid-tones back.

### Burn

A darkroom burn: extra print exposure where the photo is bright. A pale sky darkens and gets its colour back, and the
rest of the print stays as it is. Off by default. The burn follows the photo's edges.

- **Strength** (0–3 EV): how much extra exposure.
- **Threshold** (0 to +6 EV): how bright a part of the photo must be to burn, in stops over mid-grey. About +2.5 is
  where a screen's white sits; lower takes in more.

While you hold a Burn slider, the photo shows what burns, white on black.

![A Burn slider held: the rocket's white body, which burns, shows white on black](images/burn.webp)

On the tone graph, orange shading marks the tones that burn, and a dashed line shows where they print. Drag the line
sideways for the threshold, or up and down for the strength.

### Enlarger diffusion

A diffusion filter on the enlarger's lens, over the print. It scatters the light after it has passed through the
negative, and most of that light comes through the parts that print dark. So the print's dark areas spread softly into
the lighter ones around them, instead of bright areas glowing as with [Lens diffusion](#lens-diffusion). It has the
same filters and settings. Off by default.

### Glare

Stray light over the print as you look at it, which lifts the blacks a little, as on a real print. On by default.

- **Amount:** the stray light, in percent of the light.
- **Options:**
  - **Roughness:** how unevenly it falls.
  - **Softness:** a blur over it, in pixels of the render.

## Saving

**File › Save…** (⌘S), or **Save…** under the toolbar's **…** button, renders the photo at full resolution with
every effect and saves it. The Save sheet suggests
the photo's name with the film in it, so it doesn't replace the original by accident. Choose the format in its format
menu, or type its extension:

| Format | Bits per channel | Notes |
|---|---|---|
| JPEG | 8 | Quality 98% |
| TIFF | 16 | Uncompressed |
| PNG | 16 | |

Saved photos are in Display P3, with its colour profile. While it saves, a bar over the bottom of the photo shows
what it's doing, with **Cancel** (⌘.) to stop it. Quitting while it saves asks first, as the photo isn't saved if you quit.

Saving keeps the original's metadata: its EXIF, GPS and IPTC, and the camera's make, model, date, artist and
copyright. It also records the edit:

- **Software:** SpektraMac and its version.
- **Description:** a line such as "Kodak Portra 400 printed on Kodak Professional Portra Endura · +0.3 EV · halation ·
  couplers · grain · glare".
- **Keywords:** the film, the paper and SpektraMac, after the photo's own.
- **XMP:** every setting, under `spektramac:`.

**Share and Copy.** **Share**, under the toolbar's **…** button, sends the finished photo to Messages, Mail, Photos,
AirDrop and more, and **Edit › Copy** (⌘C) copies it. Each is a JPEG at full resolution with the metadata above, as Save makes
one, rendered when it's sent, so it can take a few seconds.

## Presets and film defaults

The **Preset** menu keeps settings for later.

- **Save Preset…** (⇧⌘S) saves every setting, film and paper included, as a small `.json` file.
- **Open Preset…** (⇧⌘O) applies one. A preset is plain text you can edit; a value outside its setting's range is
  brought to the nearest end of it, and a slide film shows as **Film**. The Log says what was changed.
- **Make Default for** *film* keeps the current settings for that film. Choosing the film again applies them, and
  the groups' ↩ buttons return to them. SpektraMac also starts with them if the film is the one it starts with
  (Kodak Portra 400).
- **Restore Factory Defaults** forgets them and sets everything but the exposure back to SpektraMac's defaults.

## Exporting a LUT

**File › Export LUT…** (⇧⌘E) saves the current film, paper and settings as a 3D LUT, for apps that apply LUTs to
video or photos. It's a `.cube` file (33 × 33 × 33), with sRGB in and out. A photo doesn't need to be open.

A LUT changes each colour on its own, so it can't hold what depends on neighbouring pixels or on the whole photo.
These are left out:

- grain, halation and glare;
- the burn and highlight boost;
- the diffusion filters;
- the crisper edges of the couplers' Edge contrast.

The exposure is the Exposure slider's offset.

## Keyboard shortcuts

| Command | Shortcut |
|---|---|
| Open | ⌘O |
| Save | ⌘S |
| Export LUT | ⇧⌘E |
| Copy the finished photo | ⌘C |
| Cancel saving | ⌘. |
| Undo | ⌘Z |
| Redo | ⇧⌘Z |
| Print, Film | ⌘1, ⌘2 |
| Camera, Film, Print settings | ⌥⌘1, ⌥⌘2, ⌥⌘3 |
| Show or hide the settings | ⌃⌘I |
| Zoom in, out, to fit | ⌘+, ⌘−, ⌘0 |
| Show the original | M |
| Previous, next photo | ⌘[, ⌘] (or ←, → on the photo) |
| Crop, and keep the crop | ⌘K, or C |
| Leave crop mode with the photo as it was | Esc |
| Rotate left, right | ⌘L, ⌘R |
| Log | ⌥⌘L |
| Open Preset | ⇧⌘O |
| Save Preset | ⇧⌘S |
| SpektraMac Help (this guide) | ⌘? |

## Films and papers

The menus group the films and papers by kind.

**Negatives** (printed on paper)

| Film | Paper it's made for |
|---|---|
| Fujifilm C200 | Fujifilm Crystal Archive Type II |
| Fujifilm Pro 400H | Fujifilm Crystal Archive Type II |
| Fujifilm X-Tra 400 | Fujifilm Crystal Archive Type II |
| Kodak Ektar 100 | Kodak Professional Portra Endura |
| Kodak Gold 200 | Kodak Professional Portra Endura |
| Kodak Portra 160 | Kodak Professional Portra Endura |
| Kodak Portra 400 (the default) | Kodak Professional Portra Endura |
| Kodak Portra 800, and pushed one and two stops | Kodak Professional Portra Endura |
| Kodak Ultramax 400 | Kodak Professional Portra Endura |

**Slides** (viewed directly): Fujifilm Provia 100F, Fujifilm Velvia 100, Kodak Ektachrome 100, Kodak Kodachrome 64.

**Motion picture negatives** (printed on Kodak Vision 2383): Kodak Vision3 50D, 200T, 250D and 500T, and Kodak
Verita 200D. D films are balanced for daylight, and T films for tungsten light.

**Black & White:** Kodak Double-X 5222, a motion picture negative, printed on Kodak Print Film 2302; and Kodak Tri-X
Reversal 7266, a slide, viewed directly. Each has one layer of silver in place of a colour film's three of dye.

**Papers:** Fujifilm Crystal Archive Type II, Kodak Ektacolor Edge, Kodak Professional Endura Premier, Portra Endura,
Supra Endura and Ultra Endura.

**Print films** (for motion picture negatives): Kodak Vision 2383 and Kodak Vision Premier 2393, and for
black-and-white ones Kodak Print Film 2302.

The film and paper data are by Andrea Volpato, from Spektrafilm, under CC BY-SA 4.0.
