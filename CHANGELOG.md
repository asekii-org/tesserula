# Changelog

All notable changes to this project are documented in this file.

## [0.13.0] - 2026-12-27

### Breaking

- move terminal and emulator to vtutil

## [0.12.0] - 2026-12-27

### Added

- add an example of every window type

## [0.11.0] - 2026-12-27

### Added

- download slangc when none is installed

### Fixed

- import NV12 and P010 video on NVIDIA

## [0.10.2] - 2026-12-27

### Fixed

- draw a frame after BufferEmbed#redraw

## [0.10.1] - 2026-12-27

### Fixed

- require gfxutil 0.2 and fenestra 0.5.2

## [0.10.0] - 2026-12-27

### Added

- render: draw a window through custom shaders like kitty's

### Fixed

- require gfxutil 0.1.5, which locks its font cache

## [0.9.3] - 2026-12-26

### Fixed

- window: report drag statuses by name

## [0.9.2] - 2026-12-21

### Fixed

- keep a selection when shrinking drops the blank rows it reaches

## [0.9.1] - 2026-12-21

### Fixed

- report repeated titles, keep mirrored prompts and name docks by app

## [0.9.0] - 2026-12-21

### Added

- capture screens, draw tmux panes and read the rest of kitty's protocols
- hand programs across exec, mirror remote programs and add view actions

## [0.8.0] - 2026-12-21

### Added

- read programs' escape sequences (tesserula/vt)

## [0.7.0] - 2026-12-19

### Added

- open links programs ask for (OSC 5525)

## [0.6.0] - 2026-12-19

### Added

- set the app id (OSC 176)

## [0.5.0] - 2026-12-19

### Added

- keep the terminal state escape bridges need

## [0.4.0] - 2026-12-19

### Added

- run programs on a pty and expose state for escape bridges

## [0.3.1] - 2026-12-19

### Fixed

- window: show a notification after a click on one of its id

## [0.3.0] - 2026-12-19

### Added

- share any clipboard data, serve windows, add contexts

## [0.2.0] - 2026-12-19

### Added

- draw color emoji and scroll smoothly

## [0.1.0] - 2026-12-18

### Added

- add an embeddable terminal driven from Crystal
