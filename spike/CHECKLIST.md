# M0 — Prova tecnica sull'iPhone (T16.2)

> Codice da buttare (`spike/`). Misura i rischi di ARCHITETTURA § 9 su un iPhone vero.
> Quello che il simulatore ha già mostrato, e quello che non può mostrare: `RESULTS-simulator.md`.

## 0. Avvertenze

1. **Il server di prova non ha autenticazione**: chiunque sia sulla stessa rete può mandargli file. Usarlo SOLO
   sulla rete di casa, sul vostro router o su un hotspot vostro, MAI su una rete pubblica o condivisa. Fermarlo
   con Ctrl+C a fine prova.
2. **Hotspot (prova 4) e cambio di rete (P3b)**: accendere l'hotspot di Windows può staccare il PC dalla rete di
   casa; la **Condivisione Internet del Mac** (P4b) porta il Wi-Fi del Mac sulla rete che crea lui, quindi il
   Mac **esce dal Wi-Fi di casa**: cadono la sessione SSH verso il Mac, i test dell'app sul Mac e la sessione
   di Claude su questo PC. La prova 4 si fa per ultima e, a fine prova, si spegne l'hotspot (il Mac torna da
   solo sul Wi-Fi di casa). Ogni hotspot con **WPA2 o WPA3 e una password** non banale, mai aperto: il server
   di prova non ha autenticazione (avvertenza 1). Mac: Condivisione Internet → «Opzioni Wi-Fi…» → Sicurezza
   «WPA2/WPA3 Personale» + password. Windows: Hotspot mobile → Modifica → password, banda a scelta.
3. **Avviare l'app dall'icona**, non con Run di Xcode: con il debugger attaccato iOS non sospende l'app e le
   prove in background non valgono. Dopo l'installazione: Stop in Xcode (⌘.), poi icona.
4. **Prima di ogni prova**: «Prova connessione» con l'app in primo piano. La prima volta iOS chiede di
   «trovare dispositivi sulla rete locale»: **Consenti**. Se l'hai negato: Impostazioni → Privacy e sicurezza
   → Rete locale → CutMan Prova.
5. **Firewall**: la prima volta Windows chiede il permesso per Python: «Reti private» sì. Il Mac può chiedere
   «Consentire connessioni in entrata?»: Consenti.
6. La build del Personal Team **scade dopo 7 giorni**: poi si reinstalla da Xcode.
7. La regia su Windows può avere più IP: va bene quello `192.168.x.x` (il `172.x` è una scheda virtuale).
8. **Spazio su disco**: ogni prova da 2 GB lascia 2 GB nella cartella `--dir` del server, e le prove sono
   tante (circa 30 GB in tutto). A fine giornata: § 4 «Pulizia».

## 1. Preparazione

### 1.1 Server

Il certificato si crea al primo avvio in `spike/server/` (fuori da git) e resta lo stesso: il pin non cambia
tra un avvio e l'altro. Su un altro computer il pin è diverso. Una cartella `--dir` nuova per ogni prova.

Ogni prova dice su quale computer va il server; se non lo dice, sul **Mac**.

- **Mac**: `cd ~/dev/cutman-ai_mobile && ~/.local/bin/uv run spike/server/spike_server.py --port 8711 --dir ~/dev/spike-out/P1a`
- **Windows** (nel repo): `uv run spike\server\spike_server.py --port 8711 --dir C:\spike-out\P1a`
- **Consigliato**: aggiungere `--bind <IP di rete del computer>` (per esempio `--bind 192.168.1.x`, l'IP che
  il server stampa alla riga `IP`): il server ascolta solo su quella rete e non su tutte le schede (VPN,
  schede virtuali). Senza `--bind` ascolta ovunque. Nella P3b va lasciato senza `--bind`, perché lì il
  server deve rispondere su due indirizzi.
- Opzioni di prova: `--no-keepalive` (ogni pezzo apre una connessione TLS nuova, quindi una sfida nuova
  dell'impronta) e `--throttle-mbps N` (ogni connessione al massimo N MB/s, per far durare l'invio).
- Il server stampa pin, IP, nome `.local` e la riga `cutmanprova://IP:8711?pin=…`.
- Prova del server da solo: `uv run spike/server/spike_server.py --selftest` → `SELFTEST OK`.

### 1.2 Installare l'app sull'iPhone (Mac, Xcode 26.3)

1. Terminale sul Mac: `cd ~/dev/cutman-ai_mobile && git pull --ff-only && cd spike/app && ~/tools/xcodegen/xcodegen/bin/xcodegen generate && open CutmanSpike.xcodeproj`
2. **Account Apple in Xcode** (una volta sola): Xcode → Settings (⌘,) → **Accounts** → «+» → Apple Account →
   il tuo Account Apple. Compare il «Personal Team» con il tuo nome. La password la scrivi tu, nella finestra
   di Xcode.
3. Xcode → target **CutmanSpike** → Signing & Capabilities → Team: **il tuo Personal Team**. Bundle id
   `com.artiomivanov.cutmanai.spike` (già impostato).
   **Attenzione**: `xcodegen generate` ricrea il progetto e **cancella il Team scelto**, e anche
   `spike/sim-scenarios.sh` (le prove sul simulatore, lanciate da Windows) lo rigenera sul Mac. Se il Team
   sparisce (Xcode dice «Signing requires a development team»), si sceglie di nuovo qui. Durante le prove
   sull'iPhone non vanno lanciate le prove sul simulatore.
4. iPhone collegato **col cavo** (la prima volta serve). Sull'iPhone: «Autorizza questo computer?» →
   **Autorizza** + codice.
5. **Modalità sviluppatore**: Impostazioni → Privacy e sicurezza → Modalità sviluppatore → attiva → riavvio
   → conferma. Compare solo dopo che l'iPhone è stato visto da Xcode almeno una volta.
6. Xcode: destinazione = il tuo iPhone, ⌘R. La prima volta «Preparing iPhone for development» può durare
   alcuni minuti.
7. Sull'iPhone: Impostazioni → Generali → **VPN e gestione dispositivi** → «Apple Development: …» →
   **Autorizza**. Poi di nuovo ⌘R.
8. ⌘. in Xcode, poi apri «CutMan Prova» dall'icona.

**Se Xcode 26.3 non installa su iOS 27** (per esempio «iOS 27.x is not supported by this version of Xcode»
o il supporto del dispositivo che non si scarica): fai uno screenshot del messaggio e fermati. Il ripiego è
compilare con **Xcode 27 su un Mac nel cloud e installare con TestFlight**. Serve l'account a pagamento, oggi
previsto solo da M4: è una tua decisione anticiparlo. Non aggiornare Xcode sul Mac senza dircelo: il Mac serve
anche per i test dell'app vera.

### 1.3 Configurare l'app

1. Copia la riga `cutmanprova://…` dal terminale. Dal Mac basta ⌘C: con lo stesso Account Apple e Handoff
   attivo, arriva negli appunti dell'iPhone. Da Windows mandatela, per esempio in una nota o su Telegram.
2. App → **Impostazioni** → «Incolla riga del server» → «Prova connessione» → deve dire
   `Collegato: HTTP 200`. Si può anche scrivere a mano indirizzo, porta e pin (43 caratteri).
3. Con l'impronta sbagliata la prova dice «Rifiutato: l'impronta del server non corrisponde». Va bene: è la
   protezione che funziona.

### 1.4 Cosa raccogliere da ogni prova

- **Registro dell'app**: scheda Registro → «Svuota» PRIMA della prova; alla fine «Esporta» (AirDrop al Mac o
  in una chat) → `spike-events.csv`. Il file è anche nell'app File (Sul mio iPhone → CutMan Prova).
- **Server**: la cartella `--dir` della prova (`events.csv`) + il testo del terminale (copia e incolla, compreso
  il riepilogo per client che il server stampa a fine invio e a Ctrl+C).
- Gli screenshot indicati nella prova.
- Tutto in una cartella per prova (`P1a`, `P2b`…), zippata, a noi.

Nel registro dell'app contano: `challenge_bg` (sfida TLS arrivata all'app, con lo stato dell'app in quel
momento), `bg_events_launch` (iOS ha svegliato o riavviato l'app per la sessione), `resumed_after_gap` (l'app
è rimasta ferma, cioè sospesa, per N secondi ed è stata appena risvegliata), un `launch` con un codice nuovo
(l'app è ripartita), `part_ok` / `part_failed` (con codice d'errore e motivo dell'annullamento),
`resume_plan` («Riprendi»: quanti pezzi mancano e quanti si rimandano), `enqueued` (pezzi messi in coda, con
l'indirizzo: `to <host>:<porta>`), `metrics` (per ogni pezzo: `remote=` è l'indirizzo davvero raggiunto).
`waiting_connectivity` **non compare mai** in queste prove: iOS lo manda solo alle sessioni normali, mentre
tutti i pezzi dello spike viaggiano nella **sessione in background** (qualunque cosa stia facendo l'app; zero
in tutte le prove sul simulatore). La sua assenza quindi non vuol dire niente.

Mentre prepara i pezzi (scritta «Preparazione»: circa un minuto per 2 GB) l'app tiene lo schermo acceso:
finché non compaiono gli `enqueued` / `task_sending` non c'è ancora niente in coda, e bloccare lo schermo
in quel momento sospende solo la preparazione.

## 2. Le prove

Valori di partenza: pezzi da 64 MB, se non è indicato altro. A fine invio l'app chiede da sola lo stato al
server; altrimenti «Verifica sul server» sull'invio. **Riuscita** vuol dire sempre: il server stampa
`UPLOAD … COMPLETE, sha256 OK` e l'app mostra `Server: complete`.

### Prova 1 — Certificato autofirmato con l'app sospesa (rischio 1)

Server sul **Mac** con `--no-keepalive --throttle-mbps 1`: ogni pezzo apre una connessione nuova, e iOS deve chiedere
all'app di controllare l'impronta anche mentre l'app è sospesa. Pezzi da **16 MB**, file sintetico da **1 GB**
(64 pezzi, circa 3 minuti).

1. **P1a, schermo bloccato**: «Genera e invia». Quando il registro mostra i primi `task_sending`, blocca lo
   schermo. Aspetta 5 minuti senza toccare il telefono. Sblocca, apri l'app.
2. **P1b, un'altra app davanti**: come P1a, ma invece di bloccare apri Safari e resta lì 5 minuti.
3. **P1c, processo terminato dal sistema**: come P1a, ma invece di bloccare premi «Termina il processo (exit)».
   L'app sparisce senza la chiusura forzata dall'utente, come quando iOS la chiude per memoria. Non riaprirla
   per 5 minuti.

- **Da raccogliere**: registro, `events.csv` del server, testo del terminale, screenshot della scheda Invio
  dopo la riapertura.
- **Riuscita**: tutti i pezzi arrivano senza riaprire l'app. Nel registro ci sono `resumed_after_gap` (prova
  che l'app era sospesa) seguiti da `bg_events_launch` e da `challenge_bg … ok` con lo stato `background`,
  oppure un `launch` nuovo seguito da `bg_events_launch`, per i pezzi partiti dopo il blocco. In P1c deve
  esserci un `launch` nuovo che non hai fatto tu.
- **Non riuscita**: dopo il blocco il server non riceve più `PART`, oppure mostra `TLS handshake failed`, e
  l'invio riprende solo riaprendo l'app. Allora vale il ripiego del § 9: installare il certificato sul
  telefono, oppure solo modalità serata.

### Prova 2 — File da 2 GB a pezzi (rischio 2)

Server sul **Mac**, senza opzioni. Servono 2 GB liberi sul telefono. Fai ogni prova con pezzi da **16, 64 e
128 MB**; per P2d basta 64 MB.

1. **P2a, schermo bloccato**: «Genera e invia» (2 GB). Aspetta la fine della preparazione (nel registro
   `enqueued` e i primi `task_sending`), poi blocca lo schermo e aspetta che il server stampi `COMPLETE`.
2. **P2b, un'altra app davanti**: come P2a (sempre dopo i primi `task_sending`), con Safari o YouTube in primo
   piano.
3. **P2c, Wi-Fi staccato e riattaccato**: a metà invio Impostazioni → Wi-Fi **spento** (il Centro di
   Controllo stacca soltanto) per 30 s, poi acceso. Non toccare l'app. Dopo 2 minuti: è ripartito da solo?
   Se no, «Riprendi».
4. **P2d, chiusura forzata**: a metà invio, nel selettore delle app scorri via CutMan Prova. Aspetta 1
   minuto: il server deve smettere di ricevere, ed è normale. Riapri l'app, guarda il registro, poi
   «Riprendi».

- **Da raccogliere**: registro, `events.csv`, testo del terminale con la velocità (`MB/s` nella riga
  `UPLOAD`). In P2c anche l'ora in cui hai spento e riacceso il Wi-Fi.
- **Riuscita**:
  - P2a e P2b: completo, con il tempo annotato per ogni dimensione di pezzo.
  - P2c: completo; annotare se è ripartito da solo. **Ripartito da solo** = nel terminale del server
    compaiono di nuovo righe `PART` dopo che il Wi-Fi è tornato (confrontare con l'ora annotata), e nel
    registro dell'app **nessun** `resume_plan` (cioè non è stato premuto «Riprendi»). Eventuali `part_failed`
    con il codice dicono quali pezzi sono caduti con il Wi-Fi. `waiting_connectivity` non serve qui: per la
    sessione in background iOS non lo manda mai (§ 1.4).
  - P2d: nel registro `part_failed` con «user force-quit the app»; `resume_plan` con «resend» uguale ai pezzi
    mancanti; nel server nessun pezzo accettato due volte; completo.
- **Non riuscita**: un invio che non si completa nemmeno con «Riprendi», o un pezzo rifiutato
  (`BAD HASH`, `422`).

### Prova 3 — Indirizzo che cambia, nome `.local` (rischio 3)

Server sul Mac con `--throttle-mbps 2`, così i pezzi restano in coda a lungo. 1 GB, pezzi da 16 MB.

1. **P3a, indirizzo cambiato dall'app**: «Genera e invia» verso l'IP del Mac. A metà invio: Impostazioni →
   «Nuovo indirizzo» = il nome `.local` stampato dal server → «Cambia indirizzo e rimetti in coda». L'app
   annulla i pezzi in coda, chiede al server, al nuovo indirizzo, quelli mancanti e rimette in coda solo
   quelli. Se il nuovo indirizzo non risponde, i pezzi restano annullati e non riparte niente: rifai
   «Cambia indirizzo e rimetti in coda» con l'IP.
2. **P3b, l'indirizzo vecchio sparisce davvero** (facoltativa): serve un computer con **due collegamenti
   alla stessa rete**, cavo e Wi-Fi, quindi due IP; il server senza `--bind`. «Genera e invia» verso l'IP del
   **Wi-Fi** di quel computer; a metà invio spegni il Wi-Fi del computer, senza toccare l'app: l'indirizzo
   vecchio sparisce, il cavo tiene su tutto il resto. Aspetta 2 minuti e annota cosa succede nel registro. Poi
   nell'app «Cambia indirizzo e rimetti in coda» con l'IP del **cavo**. Alla fine riaccendi il Wi-Fi.
   **Non** cambiare a mano l'IP del Mac (Configura IPv4 manualmente): un indirizzo preso a caso può essere
   già usato da un altro apparecchio (conflitto), e il Mac sparisce dall'indirizzo che usano SSH e i test.
   Se il computer non ha il cavo, salta P3b: P3a misura già il rimettere in coda verso un indirizzo nuovo.
   Se l'IP del Mac è stato cambiato comunque: Impostazioni di Sistema → Wi-Fi → Dettagli → TCP/IP →
   Configura IPv4 → **Usando DHCP**.
3. **P3c, `.local`**: indirizzo = nome `.local`, «Prova connessione», poi un invio da 100 MB. Una volta con il
   server sul Mac e una con il server su Windows. Se il nome del PC Windows ha un trattino basso (`_`, si vede
   nella riga `.local` del server), può non risolversi, ed è proprio ciò che va misurato.

- **Da raccogliere**: registro (`address_changed`, `resume_plan`, `enqueued … to <host>:<porta>`, `metrics`),
  `events.csv`, screenshot dei messaggi della prova di connessione. **L'indirizzo a cui va ogni pezzo si legge
  nel registro dell'app**: `enqueued` dice a quale indirizzo sono stati messi in coda i pezzi, `metrics …
  remote=` quale indirizzo è stato raggiunto davvero. La colonna `client` del server mostra l'IP del
  **telefono**, che non cambia: non serve a questa prova.
- **Riuscita**: P3a e P3b complete, con il tempo perso annotato. P3c: per ogni sistema «funziona» o «non
  funziona», con il messaggio.
- **Se fallisce**: i pezzi si rimettono in coda alla riapertura, e alla serata IP fisso sul router.

### Prova 4 — Hotspot senza internet (rischio 4, solo a mano)

Non c'è codice nuovo: si usa lo stesso server e lo stesso invio da 500 MB. **Farla per ultima** (avvertenza 2).

1. **P4a, Windows**: stacca il PC da internet (Wi-Fi di casa scollegato, cavo staccato). Impostazioni → Rete
   e Internet → Hotspot mobile → **attiva**. Si accende? Screenshot. Se sì: iPhone sull'hotspot; server su
   Windows; l'IP del PC sull'hotspot di solito è `192.168.137.1`; «Prova connessione» e invio da 500 MB.
2. **P4b, Mac** (il Mac esce dal Wi-Fi di casa, avvertenza 2): Impostazioni di Sistema → Generali →
   Condivisione → Condivisione Internet (condividi da un'interfaccia senza internet, verso Wi-Fi; prima
   «Opzioni Wi-Fi…» con WPA2/WPA3 e password). Si accende? Se sì: iPhone collegato, server sul Mac (IP di
   solito `192.168.2.1`), stessa prova. Spegnendola il Mac torna sul Wi-Fi di casa: verifica che lo abbia
   fatto (icona Wi-Fi, rete di casa).
3. **P4c, ripiego, hotspot di un iPhone** (se c'è un secondo iPhone): il computer si collega all'hotspot del
   telefono B, il telefono A manda.

- **Da raccogliere**: screenshot dell'hotspot acceso o dell'errore, IP usato, registro ed `events.csv`
  dell'invio.
- **Riuscita**: l'hotspot si accende senza internet, il telefono si collega, l'invio da 500 MB è completo.
- **Non riuscita**: router portatile obbligatorio alla serata.

### Prova 5 — Tre telefoni insieme (rischio 5)

App installata su 3 iPhone (§ 1.2 per ciascuno, col cavo la prima volta, «Autorizza» su ciascuno). Il
Personal Team ha limiti di app e dispositivi: se Xcode rifiuta, annota il messaggio. Server sul **PC di regia
Windows**, senza opzioni, tutti sulla stessa Wi-Fi, quella della serata se possibile.

1. **Riferimento**: un telefono da solo, 2 GB, pezzi da 64 MB. Annota i `MB/s` della riga `UPLOAD`.
2. **Tre insieme**: su tutti e tre «Genera e invia» (2 GB) entro pochi secondi. La preparazione dura circa
   un minuto (schermo acceso), poi gli invii si sovrappongono: il riepilogo del server dice quanto.
3. Durante l'invio apri CutManAI sul PC (`run.bat`) e usa la pagina della regia: resta fluida? Screenshot del
   Task Manager (CPU, disco, rete).

- **Da raccogliere**: testo del terminale con il riepilogo per client (`MB/s` per telefono, `TOTAL`,
  «max N parts at once», `PROBE`), `events.csv` (righe `probe` con il tempo di ogni richiesta), i tre
  registri, screenshot del Task Manager.
- **Riuscita**: tre invii completi e sha256 OK; numeri annotati, cioè velocità di ciascuno, totale, confronto
  con il riferimento; la pagina della regia ancora usabile.
- **Il server di prova è un processo a parte**: in produzione i telefoni e la pagina della regia saranno nello
  **stesso** processo (uvicorn) di CutManAI. Quindi «la regia resta fluida» misurato qui è un **limite
  superiore** (il caso reale può solo andare peggio, non meglio); la prova definitiva è **T16.16**, con il
  server vero. Per avere un numero e non un'impressione, avvia il server di P5 con
  `--probe http://127.0.0.1:8000/api/queue` (con CutManAI aperto da `run.bat`): ogni secondo chiede la coda
  alla pagina e ne misura il tempo; nel riepilogo a fine invio (e a Ctrl+C) c'è la riga `PROBE` con mediana,
  p95, massimo e richieste fallite. Fai partire il server prima degli invii, così ci sono anche i secondi «a
  riposo» da confrontare.
- **Da decidere con i numeri**: se il totale crolla, o la regia rallenta, si limita il numero di invii
  contemporanei.

### Prova 6 — Video HDR (rischio 6)

1. Sull'iPhone: Impostazioni → Fotocamera → Registra video → **Video HDR attivo**. Registra 10-20 secondi in
   4K a 30 fps.
2. App → «Scegli un video dalla galleria» → quel video. Alla domanda sulla galleria: **accesso completo**,
   così l'app legge l'originale e non una copia. Nel registro la riga `prepared` deve dire
   `original resource com.apple.quicktime-movie` e non `picker copy`.
3. Sul computer, il file ricevuto (`<id>_IMG_xxxx.MOV` nella cartella `--dir`):
   `ffprobe -v error -select_streams v:0 -show_entries stream=codec_name,profile,pix_fmt,color_space,color_transfer,color_primaries:stream_side_data -of default <file>`
4. Per confronto: AirDrop dello stesso video al Mac (Opzioni → «Tutti i dati delle foto») e
   `shasum -a 256` di entrambi i file.
5. Fino al reel: il file in CutManAI (Importa), approva una clip, render del reel, confronta i colori con il
   video sul telefono (screenshot affiancati).

- **Da raccogliere**: uscita di `ffprobe`, i due sha256, registro, screenshot del confronto dei colori.
- **Riuscita del trasferimento** (il criterio è `ffprobe`): `pix_fmt` a 10 bit (`yuv420p10le`),
  `color_transfer` HLG (`arib-std-b67`), `color_primaries` `bt2020`, i dati Dolby Vision presenti, e nel
  registro `original resource`. Lo sha256 uguale alla copia AirDrop è una conferma in più. Se è diverso non
  conta come fallimento: AirDrop può mandare una versione diversa dell'originale.
- **Colori del reel**: se sono slavati o sbagliati, la regola resta «HDR spento» (ARCHITETTURA § 8) finché il
  render non converte i colori.

## 3. Cosa mandarci

Una cartella zip per prova, con registro dell'app, `events.csv`, testo del terminale e screenshot. Più una riga
per prova: riuscita sì/no e cosa hai visto di strano.

## 4. Pulizia (a fine prove)

1. **Cartelle del server**: cancella le cartelle `--dir` di tutte le prove (Mac: `~/dev/spike-out/`, Windows:
   `C:\spike-out\`), dopo averle zippate per noi (§ 3). Sono circa 30 GB.
2. **iPhone**: nell'app, scheda Invio, «Elimina» su ogni invio (cancella i pezzi preparati, fino a 2 GB per
   invio); poi si può eliminare l'app «CutMan Prova» (tieni premuta l'icona → Rimuovi app → Elimina app), che
   cancella anche il registro. Se hai attivato il Video HDR per la prova 6, rimettilo com'era.
3. **Firewall di Windows**: se alla prima prova hai consentito Python (avvertenza 5), togli il permesso:
   Pannello di controllo → Windows Defender Firewall → «Consenti app o funzionalità…» → Modifica
   impostazioni → togli le righe `python` aggiunte quel giorno (o «Rimuovi»). Sul Mac: Impostazioni di
   Sistema → Rete → Firewall → Opzioni → togli `python3`, se c'è.
4. **Hotspot**: spenti (Windows e Mac), e il Mac di nuovo sul Wi-Fi di casa (prova 4).
5. **Il server di prova** spento (Ctrl+C) su tutti i computer.
