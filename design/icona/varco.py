#!/usr/bin/python3
# Le varianti di «Varco» come icone vere di Icon Composer, nei sei stili del Mac.
#   swift varco.swift && /usr/bin/python3 varco.py      scrive uscita/varco-<variante>/Wavo.icon e uscita/png/
# Fondo pieno, segno pieno, niente sfumature. Nello stile «Tinta» il segno va chiaro, se no sparisce sul fondo scuro.
import json, os, shutil, subprocess

QUI = os.path.dirname(os.path.abspath(__file__))
OUT = QUI + "/uscita"
IC = "/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool"
STILI = ["Default", "Dark", "ClearLight", "ClearDark", "TintedLight", "TintedDark"]

TE, GRAFITE, LATTE = "C9E4CA", "141614", "F4F5F1"
FRAGOLA = "F71735"


def col(h, a=1.0):
    r, g, b = (int(h[i:i + 2], 16) / 255 for i in (0, 2, 4))
    return "extended-srgb:%.5f,%.5f,%.5f,%.5f" % (r, g, b, a)


def riempi(chiaro, scuro, tinta="FFFFFF"):
    return [{"value": {"solid": col(chiaro)}}, {"appearance": "dark", "value": {"solid": col(scuro)}},
            {"appearance": "tinted", "value": {"solid": col(tinta)}}]


def gruppo(nome, immagine, fill, ombra=0.3):
    return {"name": nome,
            "layers": [{"name": nome, "image-name": immagine, "glass": True, "opacity": 1.0, "fill-specializations": fill,
                        "position": {"scale": 1, "translation-in-points": [0, 0]}}],
            "shadow": {"kind": "neutral", "opacity": ombra}, "specular": True,
            "translucency": {"enabled": False, "value": 0.0}}


# variante: (fondo chiaro, fondo scuro, segno chiaro, segno scuro, strati)
VARIANTI = {
    "originale":  (TE, GRAFITE, GRAFITE, TE, None),
    "sottile":    (TE, GRAFITE, GRAFITE, TE, None),
    "orizzonte":  (TE, GRAFITE, GRAFITE, TE, None),
    "insenatura": (TE, GRAFITE, GRAFITE, TE, None),
    # due strati: sopra il disco pieno, sotto l'acqua più chiara; il vetro li stacca un poco
    "marea":      (TE, GRAFITE, GRAFITE, TE, ("5F7D63", "6F8F73")),
    # il contrario: grafite sempre, disco verde tè, anche in chiaro
    "notte":      (GRAFITE, "0C0D0C", TE, TE, None),
    # «Marea» in rosso fragola (F71735), tre modi di metterlo
    "fragola":        (FRAGOLA, GRAFITE, GRAFITE, FRAGOLA, ("851624", "851624")),
    "fragola-latte":  (LATTE, GRAFITE, FRAGOLA, FRAGOLA, ("F97A8E", "851624")),
    "fragola-notte":  (GRAFITE, "0C0D0C", FRAGOLA, FRAGOLA, ("851624", "851624")),
}


def documento(nome, v):
    fondo_c, fondo_s, segno_c, segno_s, strati = v
    cartella = f"{OUT}/varco-{nome}/Wavo.icon"
    shutil.rmtree(cartella, ignore_errors=True)
    os.makedirs(cartella + "/Assets")
    gruppi = []
    if strati:
        sorgente = "marea" if nome.startswith("fragola") else nome
        for parte in ("sopra", "sotto"):
            shutil.copy(f"{QUI}/segni/varco-{sorgente}-{parte}.svg", f"{cartella}/Assets/{parte}.svg")
        acqua_c, acqua_s = strati
        gruppi = [gruppo("sopra", "sopra.svg", riempi(segno_c, segno_s)),
                  gruppo("sotto", "sotto.svg", riempi(acqua_c, acqua_s, "D8D8D8"), 0.2)]
    else:
        shutil.copy(f"{QUI}/segni/varco-{nome}.svg", f"{cartella}/Assets/segno.svg")
        gruppi = [gruppo("segno", "segno.svg", riempi(segno_c, segno_s))]
    doc = {"fill-specializations": [{"value": {"solid": col(fondo_c)}}, {"appearance": "dark", "value": {"solid": col(fondo_s)}}],
           "groups": gruppi, "supported-platforms": {"squares": "shared"}}
    json.dump(doc, open(cartella + "/icon.json", "w"), indent=2)
    return cartella


os.makedirs(OUT + "/png", exist_ok=True)
import sys
SOLO = sys.argv[1:]
for nome, v in VARIANTI.items():
    if SOLO and nome not in SOLO: continue
    icona = documento(nome, v)
    for stile in STILI:
        subprocess.run([IC, icona, "--export-image", "--output-file", f"{OUT}/png/varco-{nome}-{stile}.png", "--platform", "macOS",
                        "--rendition", stile, "--width", "1024", "--height", "1024", "--scale", "1", "--design-generation", "27"],
                       check=True, capture_output=True)
    print(nome)
