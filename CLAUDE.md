# Working on SpektraMac

CONTRIBUTING.md says how this repository works: building, testing, the simulation and pull requests. Read the parts your
change touches before you start. This file says only what's easy to miss: the tests have to change with the app.

## A change to the app changes its tests

Most tests check a fixed list of views, actions and animations. A change to one of them fails a test, and something new
isn't checked until a test is added for it. So in the same pull request as the change:

- **A view that looks different** fails its picture (CONTRIBUTING.md, Pictures). Look at the attached difference. If
  the change is meant, approve the new picture with `tools/approve-pictures.py`, and name each changed picture in the
  pull request.
- **A new view, window or mode** gets a picture, and an accessibility audit in the UI tests.
- **A new action**, a control or a command, gets a cost test (What each action costs), a timing test (How long each
  action takes) and a count of what it makes SwiftUI evaluate (App tests).
- **A new animation** gets a hitch test (Animations without a hitch).
- **A new keyboard shortcut** goes in `testMenuShortcuts`. Menu items and buttons need nothing: the UI tests find and
  press each one.
- **A renamed or moved control** breaks the UI tests that find it by its accessibility name or its place: update them.

## When a test fails

A failing test is a finding about the app first: find out why before changing the test.

- Don't approve a picture, record a baseline, raise a limit or a count, or skip or delete a test to make a run pass.
- A change meant to cost more, take longer or evaluate more gets its baselines recorded again (CONTRIBUTING.md, What
  each action costs), and the pull request says what changed, by how much, and why.
- Run `tools/test.sh`, and `tools/test.sh --slow` for a change to what the app shows (CONTRIBUTING.md, Build and test).
- Merge a pull request that changes the tests, their pictures or their baselines only when the maintainer says to, and
  only once `gate/fast` has passed on its latest commit.
