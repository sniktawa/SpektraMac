# Accessibility

## The aim

SpektraMac aims to work with every accessibility feature macOS offers, as Apple's own apps do: VoiceOver, Voice
Control, Full Keyboard Access, Switch Control, Zoom, Increase Contrast, Reduce Transparency, Reduce Motion and
Differentiate Without Colour. It's built from the system's own controls wherever it can (see
[Native first](CONTRIBUTING.md#native-first)), and they bring most of this with them. Where a control is SpektraMac's
own, it should work as well as a system one. Anything that falls short is a bug, not a feature to ask for.

## Without seeing the screen

SpektraMac is about how a photo looks, and judging a film's look takes sight: VoiceOver can't describe how the colours
turned out. Everything else is meant to work without seeing the screen. VoiceOver names the film, the paper and every
setting, so opening a photo, adjusting it, using presets and film defaults, and saving should all work.

## Where it works

SpektraMac runs on macOS 27 or newer, with the accessibility features built into macOS (System Settings ›
Accessibility). Assistive technology from other makers hasn't been tried.

## New in the next release

From the release after 1.3:

- VoiceOver reads each group of settings by its name and whether it's open, its Reset arrow as a button and its on/off
  circle as a switch, and each slider's and strip's value with its unit, such as "+1.3 EV".
- It names the window's areas as it moves into them: the photo and the settings.
- It describes the photo by its file name, film and paper, and the tone graph as one item that says how its points
  print.
- On the Exposure strip, VoiceOver's actions (VO-Command-Space) go to each metering mark.
- On a slider, VoiceOver's increment and decrement, and the arrow keys with Full Keyboard Access, move to the next
  line of its ruler, as a drag does. To type a value, between lines too, use Type Value in VoiceOver's actions, or
  press Return with Full Keyboard Access.
- An assistive app can set a slider under Options, or a strip such as Exposure, to any value: it lands on the nearest
  step, as a typed value or a drag does.
- Increase Contrast makes the sliders' fill and value line stronger.
- With several photos open, VoiceOver finds the strip of thumbnails as one item, Photos, which says the open photo's
  name and its place among them, such as "IMG_0042.jpg, 3 of 12". Its increment and decrement go to the next and the
  previous photo, as the arrow keys do with Full Keyboard Access, and View › Next Photo (⌘]) and Previous Photo (⌘[)
  from anywhere. With Reduce Motion on, the thumbnails don't grow under the pointer, and the strip goes to the
  photo chosen at once, without gliding.

This is new, so reports are especially welcome.

## Known limitations

- Holding a Burn slider to see what burns, and pointing at a metering mark's dot to see what it meters, need a
  pointer: VoiceOver, Full Keyboard Access and Switch Control can't hold or point at a control.
  The settings themselves work; only those previews are out of reach.
- The thumbnails of the photos open together grow only under a pointer. Without one they stay small: VoiceOver
  names each photo as it goes through them, but nothing shows them larger short of opening them.
- With Full Keyboard Access, the arrow keys step the Exposure strip a tenth of a stop at a time and don't stop on a
  metering mark: putting the exposure on a mark takes a click on its dot, or VoiceOver's actions.
- What each metering mark meters shows in the bubble of its dot, with the pointer on it, and whether the exposure is
  on a mark only in its dot's colour. VoiceOver's actions on the Exposure strip name the marks, but don't say either.
- In 1.3 and earlier, VoiceOver reads the settings poorly: a group's toggle without its name, and values without
  their units. The next release fixes it.
- Voice Control, Switch Control, Zoom, Reduce Transparency, Reduce Motion and Differentiate Without Colour haven't
  been checked one by one yet.

## Reporting a barrier

[Open an issue with the Accessibility barrier form](https://github.com/nainajnahO/SpektraMac/issues/new?template=accessibility.yml).
It asks what you were doing, what you were using and what got in the way, and labels the issue `accessibility`.
