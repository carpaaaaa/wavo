# Third party notices

Wavo is released under the GPL-3.0. It includes or builds on the following work.

## Plus Jakarta Sans

The typeface used by the app (`apps/mac/Resources/Fonts`). Copyright the Plus Jakarta Sans Project Authors.
Licensed under the SIL Open Font License 1.1: see `apps/mac/Resources/Fonts/OFL.txt`.

## Unbounded

The wide name style on profiles (`apps/mac/Resources/Fonts`, and the same file in the Windows client). Copyright 2022
The Unbounded Project Authors. Licensed under the SIL Open Font License 1.1: see `Unbounded-OFL.txt` in the same
folder.

## Bricolage Grotesque and Instrument Serif

Two of the name styles on profiles (`apps/mac/Resources/Fonts`). Copyright 2022 The Bricolage Grotesque Project
Authors and Copyright 2022 The Instrument Serif Project Authors. Licensed under the SIL Open Font License 1.1: see
`BricolageGrotesque-OFL.txt` and `InstrumentSerif-OFL.txt` in the same folder.

## Lyrics timing code

The lyrics parsing, word timing estimation and version selection in `Packages/PlayerCore/Sources/PlayerCore/Lyrics`
started from the lyrics code of Charland, by the same author, released under the GPL-3.0.

## Web player ad handling

Parts of `Packages/PlayerWeb` are adapted from the Search browser by Office Commun, released under the MIT licence.
The full notice is in `Packages/PlayerWeb/THIRD_PARTY_NOTICES.md`.

## Sparkle

The Mac app downloaded from the website updates itself with Sparkle (https://sparkle-project.org), by the Sparkle
Project contributors, released under the MIT licence. It is linked as a Swift package (`apps/mac/project.yml`); the
licence and notices travel inside `Sparkle.framework`.

## Velopack

The Windows client is installed and updated by Velopack (https://velopack.io), by Velopack Ltd. and contributors,
released under the MIT licence (NuGet package `Velopack` in `apps/windows/src/App/App.csproj`, and the `vpk` tool in
`apps/windows/Scripts/pacchetto.sh`).

## Services

The app talks to public services run by others (music catalogues, lyrics databases, open music archives). Their
names and data belong to their owners; no code or data from them is redistributed here.
