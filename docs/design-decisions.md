# Design decisions

Why SpektraMac is the way it is, where the code doesn't say: what was considered and left out, and
the reason. The newest first.

## A folder knows its last photo by its path

4 December 2026 · [#388](https://github.com/nainajnahO/SpektraMac/issues/388)

A folder opens on the photo of it that was open last, found by the folder's path. A share that
comes back under another path, or a folder renamed or moved, opens on its first photo instead.
Accepted: the edits are kept by the files' contents, so none is lost, and the photo is a click
away on the strip.

- Knowing the folder at another path takes a bookmark of each folder, or a match by its name,
  which can take another folder of the same name for it.

## No Quick Look step for a RAW file's thumbnail

4 December 2026 · [#355](https://github.com/nainajnahO/SpektraMac/issues/355)

Quick Look was suggested for a RAW file whose own preview won't do, before the thumbnail is read
from the photo. A RAW file's thumbnail is its camera's preview, or else read from the photo.

- Of nine cameras' sample RAW files (raw.pixls.us: Fujifilm, Sony, Nikon, Canon, Panasonic,
  Olympus, four of them in a crop mode), eight had a preview that would do, in 8–70 ms.
- Of an iPhone's DNG, Quick Look gives a thumbnail all black, and no failure.

What this leaves out: a RAW file whose preview isn't the photo's shape is read from the photo, of
the nine an Olympus E-M10 Mark IV's in 16:9, with a 4:3 preview: 252 ms on an M1 Pro, where Quick
Look's took 65 ms, and on a server all of the file.

## No thumbnail cache of the app's own

2 December 2026 · [#355](https://github.com/nainajnahO/SpektraMac/issues/355)

A cache of the thumbnails on disk was suggested, to have them again after a launch. The app keeps
none: the strip's thumbnails are in memory, up to 64 MB of them.

- macOS keeps Quick Look's thumbnails between launches, which the strip's are of most photos: 56 ms
  for a 12 MP JPEG the first time and 1–4 ms after, on an M1 Pro.
- The strip makes the thumbnails near those in view, not all of a folder's.
- A cache needs a limit to its size, a way to tell a file that has changed, and a way to clear it.

What this leaves out: some thumbnails are made again after each launch. A RAW file's is the
preview the file holds of itself, or read from the photo where it holds none: 55 ms for a 12 MP
DNG, not timed for a camera's larger files. So is a JPEG's where Quick Look gives its camera's
small preview, with black bands, as of a Canon EOS 250D's: read from the photo, not timed.

## One Open… command, for photos and folders

2 December 2026 · [#355](https://github.com/nainajnahO/SpektraMac/issues/355)

The issue asked for File › Open Folder…. There is no such command: File › Open… takes a photo,
several, or a folder.

- One command and one panel for everything that can be opened, not a menu item for each kind. A
  second command would open the same panel with another filter.

What this leaves out: the menu doesn't say that a folder can be opened. The guide does.

## The strip is in the toolbar, not a sidebar or a filmstrip

2 December 2026 · [#355](https://github.com/nainajnahO/SpektraMac/issues/355)

A sidebar of thumbnails on the left was suggested, with a filmstrip under the photo for narrow
windows. The thumbnails are a strip in the toolbar.

- A sidebar takes width from the photo, and a filmstrip height. The strip in the toolbar takes
  neither.

What this leaves out: a window too narrow for the strip has none, which with the settings showing
is one under about 945 pt wide. ← and →, and the View menu, still step through the photos.

## No Previous and Next buttons

2 December 2026 · [#355](https://github.com/nainajnahO/SpektraMac/issues/355)

The issue asked for previous and next as buttons. The toolbar has none.

- The strip is the control on screen: a click on a thumbnail opens that photo.
- ← and →, and View › Previous Photo and Next Photo, step through them.
- Two more buttons would take their room from the strip. Save… and Share are under … already,
  for the room it takes.

What this leaves out: with the strip hidden, or in a window too narrow for it, nothing on screen
steps through the photos.

## No folder home

2 December 2026 · [#355](https://github.com/nainajnahO/SpektraMac/issues/355)

A start screen of folders was suggested, with favourites above the folders opened lately, and a Home
button in the toolbar to go back to it. It is not built.

- A home screen is a second layer in an app of one window, as a grid would be (below).
- File › Open Recent lists the folders opened lately, and a folder opens on the photo of it that
  was open last.
- macOS has the favourites: a folder dragged into Finder's sidebar is in every Open panel,
  SpektraMac's too.

What this leaves out is one click from an open folder to the list of folders: Open Recent is two.

## A strip of thumbnails, not a grid

2 December 2026 · [#355](https://github.com/nainajnahO/SpektraMac/issues/355)

The photos opened together are in a strip of thumbnails in the toolbar. A grid of thumbnails in
place of the photo, with G to switch between the two, was suggested and is not built, for now.

- A grid is a new layer in the app, which goes against its minimal, simple foundation.
- The strip sits modestly in the toolbar and already gives a good overview of the photos, with the
  sorting tucked away in View › Sort By.
- The strip doesn't give the overview a grid would of a thousand photos or more. A folder of that
  many is not what opening a folder is for here, so it isn't a case to build for.
