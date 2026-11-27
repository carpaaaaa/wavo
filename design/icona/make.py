#!/usr/bin/python3
# Le icone di prova di Wavo: documenti veri di Icon Composer, fondo pieno (verde tè in chiaro, grafite in scuro), un
# segno solo, di vetro. ictool le disegna come icone del Mac nei sei stili.
#   swift segni.swift && /usr/bin/python3 make.py      scrive uscita/<segno>/Wavo.icon e uscita/png/<segno>-<stile>.png
# Serve il python di sistema: quello di Homebrew non ha PIL.
import json, os, shutil, subprocess, sys

QUI = os.path.dirname(os.path.abspath(__file__))
OUT = QUI + "/uscita"
IC = "/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool"
STILI = ["Default", "Dark", "ClearLight", "ClearDark", "TintedLight", "TintedDark"]
SEGNI = sys.argv[1:] or ["cresta", "onda", "varco", "gemelle"]

# fondo e segno, in chiaro e in scuro: verde tè e grafite, senza sfumature
FONDO = ("C9E4CA", "141614")
SEGNO = ("161714", "C9E4CA")


def col(h, a=1.0):
    r, g, b = (int(h[i:i + 2], 16) / 255 for i in (0, 2, 4))
    return "extended-srgb:%.5f,%.5f,%.5f,%.5f" % (r, g, b, a)


def documento(nome):
    cartella = f"{OUT}/{nome}/Wavo.icon"
    shutil.rmtree(cartella, ignore_errors=True)
    os.makedirs(cartella + "/Assets")
    shutil.copy(f"{QUI}/segni/{nome}.svg", cartella + "/Assets/segno.svg")
    doc = {
        "fill-specializations": [{"value": {"solid": col(FONDO[0])}},
                                 {"appearance": "dark", "value": {"solid": col(FONDO[1])}}],
        "groups": [{
            "name": "segno",
            "layers": [{
                "name": "segno", "image-name": "segno.svg", "glass": True, "opacity": 1.0,
                "fill-specializations": [{"value": {"solid": col(SEGNO[0])}},
                                         {"appearance": "dark", "value": {"solid": col(SEGNO[1])}}],
                "position": {"scale": 1, "translation-in-points": [0, 0]},
            }],
            "shadow": {"kind": "neutral", "opacity": 0.35},
            "specular": True,
            "translucency": {"enabled": False, "value": 0.0},
        }],
        "supported-platforms": {"squares": "shared"},
    }
    json.dump(doc, open(cartella + "/icon.json", "w"), indent=2)
    return cartella


def disegna(icona, uscita, stile):
    subprocess.run([IC, icona, "--export-image", "--output-file", uscita, "--platform", "macOS", "--rendition", stile,
                    "--width", "1024", "--height", "1024", "--scale", "1", "--design-generation", "27"],
                   check=True, capture_output=True)


os.makedirs(OUT + "/png", exist_ok=True)
for nome in SEGNI:
    icona = documento(nome)
    for stile in STILI:
        disegna(icona, f"{OUT}/png/{nome}-{stile}.png", stile)
    print(nome, "fatto")
