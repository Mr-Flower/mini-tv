# Mini TV

Una piccola TV da scrivania che riproduce in ordine gli episodi delle tue serie. Si accende, riprende da dove eri rimasto e si comanda con due manopole. Dentro ci sono un Raspberry Pi 4, uno schermo da 5 pollici e una cassa, in un case stampato in 3D.

Lo stesso programma funziona anche su un PC Linux, come AppImage.

<p>
<img src="immagini/fronte.png" width="49%" alt="Il case visto da davanti: schermo, due manopole e griglia della cassa sul fianco">
<img src="immagini/retro.png" width="49%" alt="Il case visto da dietro: quattro lamelle inclinate e la presa USB-C">
</p>
<p>
<img src="immagini/menu.png" width="49%" alt="Il menu delle serie">
<img src="immagini/pausa.png" width="49%" alt="Un episodio in pausa">
</p>

## Stato

| Parte | Stato |
|---|---|
| Programma (menu, ripresa, volume, sottotitoli) | funziona su PC, con test automatici |
| AppImage per PC | funziona, richiede `mpv` installato |
| Conversione degli episodi | funziona, provata su un episodio vero |
| Anteprima nel browser | completa |
| Case | modellato, **mai stampato**: alcune misure sono provvisorie |
| Raspberry: manopole, audio, avvio automatico, cartella di rete | da fare |

## Uso su PC

Serve `mpv`. Scarica l'AppImage dalla pagina delle release, poi:

```bash
chmod +x MiniTV-x86_64.AppImage
./MiniTV-x86_64.AppImage
```

Le serie vanno nella cartella `MiniTV` della tua home, creata al primo avvio. **Non serve convertire i video**: mpv legge gli originali.

| Tasto | Cosa fa |
|---|---|
| ↑ ↓ | scorre le serie; durante un episodio apre il menu |
| Invio | avvia, pausa; tenuto premuto chiude |
| ← → | volume |
| M | muto; tenuto premuto apre i sottotitoli |
| A D | indietro e avanti di 10 secondi (solo PC) |
| Pag↑ Pag↓ | episodio precedente e successivo (solo PC) |
| F, F11, doppio clic | schermo intero, ricordato insieme al monitor (solo PC) |
| Esc | esce dallo schermo intero, poi chiude |

Dai sorgenti: `tv/minitv` avvia la versione TV, `MINITV_PC=1 tv/minitv` quella per PC. Entrambe accettano un'altra cartella come primo argomento.

## Le serie

Una cartella per serie; il nome della cartella è quello che appare nel menu. Dentro possono esserci sottocartelle per stagione.

```
~/MiniTV/
├── Dragon Ball Z/
│   ├── Dragon Ball Z - S01E01 - Il misterioso combattente.mkv
│   └── Dragon Ball Z - S01E02 - ....mkv
└── Lupin III/
    └── Stagione 1/
        └── 1x01.mkv
```

Non serve rinominare i file: vengono riconosciute le forme più comuni (`S01E05`, `1x05`, `Episodio 5`, `- 05`) e l'episodio 2 viene prima del 10.

### Link e canali in diretta

Al posto dei video, una cartella può contenere un file `.m3u` con un link per riga (`http`, `https`, `rtsp`, `rtmp`):

```
#EXTM3U
#EXTINF:-1,Serie - S01E01 - Titolo
http://server/serie/episodio1.mkv
#EXTINF:-1,Serie - S01E02 - Titolo
http://server/serie/episodio2.mkv
```

- Un link a un **file video** (`.mkv`, `.mp4`...) è un episodio: vanno in fila nell'ordine scritto e la posizione viene ricordata. Per riprendere a metà, il server deve permettere di saltare avanti nel file, come fanno di solito NAS e Jellyfin.
- **Ogni altro link** è un canale in diretta e diventa una voce del menu, con il nome scritto in `#EXTINF`. Se è l'unico della cartella prende il nome della cartella.
- Un `.m3u` messo direttamente nella cartella principale prende il nome del file.
- I link possono contenere password: non condividere questi file.

## Come funziona la TV

- **Manopola serie:** gira per scorrere, premi per avviare o mettere in pausa, tieni premuto per spegnere.
- **Manopola volume:** gira per regolare, premi per il muto, tieni premuto per scegliere i sottotitoli.
- La serie cambia solo su conferma. Se apri il menu durante un episodio e non tocchi niente per 15 secondi, l'episodio riprende.
- A fine episodio parte il successivo; a fine serie si torna al menu.
- Ogni serie ricorda episodio, minuto e sottotitoli. La posizione è salvata ogni 10 secondi, quindi regge anche se manca la corrente.
- Un file rovinato viene saltato. Se un link non risponde si torna al menu con un avviso.
- Una diretta non ha barra né ripresa e continua dietro il menu; dopo una pausa di oltre 20 secondi riparte da adesso.
- Le serie in 4:3 restano in 4:3, con le barre nere ai lati: l'immagine non viene mai stirata.

Per provarla senza hardware apri `anteprima/index.html` in un browser.

## Convertire gli episodi

Serve solo per la Raspberry, per occupare meno spazio sulla microSD. Conviene farlo sul PC, prima di copiare. Richiede `ffmpeg`.

```bash
conversione/converti.py ORIGINALI DESTINAZIONE           # converte ciò che manca
conversione/converti.py ORIGINALI DESTINAZIONE --segui   # e resta in attesa di nuovi episodi
```

Produce H.265 a 8 bit, al massimo 800x480, audio AAC stereo, con tutte le lingue e i sottotitoli. Gli originali non vengono toccati. L'episodio di prova (24 minuti, 1080p) è passato da 762 a 114 MB: a quel peso su una scheda da 128 GB stanno circa 1000 episodi.

## Hardware

| Pezzo | Note |
|---|---|
| Raspberry Pi 4 | con alimentatore USB-C |
| Waveshare 5inch DSI LCD, 800x480 | versione **base**: il case non è fatto per la (B) |
| 2 encoder rotativi KY-040 | con pulsante |
| Amplificatore I2S MAX98357A | |
| Cassa 20x40 mm, 4 ohm 3 W | spessore massimo 8 mm |
| microSD | 128 GB bastano per circa 1000 episodi convertiti |
| Prolunga USB-C da pannello | corta, con spinotto compatto ad angolo |

### Collegamenti previsti (non ancora provati)

| Componente | Pin (numerazione BCM) | Alimentazione |
|---|---|---|
| Encoder serie | CLK 17, DT 27, SW 3 | 3,3 V |
| Encoder volume | CLK 22, DT 23, SW 24 | 3,3 V |
| MAX98357A | BCLK 18, LRC 19, DIN 21 | 5 V |

Il pulsante della manopola serie è sul GPIO 3 perché quel pin può riaccendere la Raspberry spenta.

## Case

Modello parametrico in [build123d](https://github.com/gumyr/build123d), `case/case.py`. Misura circa 160 x 89 x 50 mm, senza piede e manopole. Si chiude a incastro, senza viti, con feritoie a 45° contro la polvere e un piede unico.

```bash
uv venv --python 3.12 .venv
uv pip install --python .venv/bin/python -r case/requirements.txt
.venv/bin/python case/case.py      # crea STEP e STL in case/out/
```

Lo script controlla da solo collisioni e spazi minimi di montaggio. Gli STL sono già orientati per la stampa; il materiale previsto è il PETG.

**Prima di stampare tutto:**
1. Misura con il calibro encoder, cassa e presa USB, e correggi i valori segnati PROVVISORIE in `case.py`.
2. Stampa `prova_frontale`, `prova_chiusura_guscio` e `prova_chiusura_retro` per verificare schermo e incastri.
3. Se il retro entra duro, aumenta `SNAP_FIT`.

I file `segni_*` sono il riempimento facoltativo, in un secondo colore, delle tacche sulle manopole.

A montaggio finito controlla la temperatura con `vcgencmd measure_temp`: sotto i 70 °C va bene, altrimenti servono più feritoie.

## Struttura

| Cartella | Contenuto |
|---|---|
| `tv/` | programma: script Lua per mpv, avvio, test, AppImage |
| `conversione/` | conversione degli episodi e test |
| `case/` | modello 3D |
| `anteprima/` | anteprima interattiva dell'interfaccia |
| `PRODUCT.md` | scelte di prodotto |

## Sviluppo

```bash
python3 tv/test_minitv.py             # circa due minuti, richiede mpv e ffmpeg
python3 conversione/test_converti.py
tv/appimage/crea.sh APPIMAGETOOL RUNTIME
```

## Da fare

- [ ] Collegare le manopole e tradurle nei comandi del programma
- [ ] Audio I2S
- [ ] Avvio automatico e spegnimento della Raspberry
- [ ] Cartella di rete `MiniTV` per caricare gli episodi via Wi-Fi
- [ ] Verificare fluidità e temperatura sulla Pi 4
- [ ] Stampare e provare il case

### Versione 2

- [ ] Decidere lo schermo da 7 pollici: modello, risoluzione, misure
- [ ] Rendere il case più riconoscibile, con una forma tutta sua
- [ ] Case parametrico nelle quattro versioni:

| | Raspberry Pi 4 | Raspberry Pi 5 |
|---|---|---|
| **5 pollici** | modellato, da stampare | da fare |
| **7 pollici** | da fare | da fare |

- [ ] Per la Pi 5 verificare cavo DSI (connettore diverso), posizione delle porte, calore e alimentatore
- [ ] Per il 7 pollici adattare la risoluzione in `converti.py`, se lo schermo supera 800x480

### Pubblicazione

- [ ] Guida completa: acquisti, stampa, montaggio, collegamenti, installazione
- [ ] Elenco dei pezzi consigliati per ogni versione, con link Amazon
- [ ] Foto delle versioni stampate e montate
- [ ] Modelli su MakerWorld, **solo dopo averli stampati e provati**
- [ ] Scegliere le licenze di codice e modelli
- [ ] Controllare la cronologia (l'email dei commit diventa visibile) e rendere pubblica la repo
- [ ] Una release per ogni versione

## Crediti

Il font è M PLUS Rounded 1c, con licenza SIL Open Font License (`tv/mpv/OFL.txt`). Nessun video è incluso.
