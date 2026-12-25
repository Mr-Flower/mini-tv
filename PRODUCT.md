# Product

<!-- impeccable:product-schema 1 -->

## Platform

web

L'anteprima è una pagina web; l'interfaccia finale è disegnata da uno script per mpv su Raspberry Pi 4 e deve usare solo ciò che mpv sa disegnare: testo, forme piene, immagini.

## Stack
delegated: anteprima in un solo file HTML statico, senza dipendenze.

## Users
Chi possiede la mini TV, seduto alla scrivania a 30-50 cm dallo schermo, spesso mentre fa altro. Vuole accendere e continuare la serie da dove era rimasto.

## Product Purpose
Una piccola TV autonoma che riproduce in ordine gli episodi delle serie caricate in cartelle. Funziona se in un gesto si riprende a guardare.

## Operating Context
Schermo da 7 pollici, 1024x600 (o da 5, 800x480), dentro un case stampato in 3D. Nessuna tastiera, nessun touch: solo due manopole rotative che si possono premere.

## Capabilities and Constraints
- Le serie stanno in `MiniTV`, nella home, sia su PC sia su Raspberry. Una cartella per serie; il nome della cartella è il nome nel menu.
- Manopola serie: gira per scorrere, premi per avviare o mettere in pausa, tieni premuto per spegnere.
- Girare la manopola serie durante un episodio apre il menu e mette in pausa; dopo 15 secondi senza comandi l'episodio riprende.
- Manopola volume: gira per regolare, premi per il muto, tieni premuto per scegliere i sottotitoli e, premendo ancora, l'audio. Nel menu gira per scegliere l'episodio.
- Serie ed episodio cambiano solo su conferma. Gli episodi vanno in fila; a fine serie si torna al menu.
- Ogni serie ricorda episodio, minuto, sottotitoli e audio.
- Versione PC (AppImage): stessa interfaccia da tastiera, più avanti e indietro, schermo intero.
- I sottotitoli stanno in basso e non vanno coperti durante la visione.

## Evidence on Hand
Nell'anteprima nomi, episodi e immagini sono di esempio.

## Product Principles
- Un gesto per continuare a guardare.
- Tutto si legge a mezzo metro.
- Mai coprire il video senza che sia stato chiesto.
