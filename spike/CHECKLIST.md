# M0 — Prova tecnica sull'iPhone (T16.2)

> Codice da buttare (`spike/`). Misura i rischi di ARCHITETTURA § 9 su un iPhone vero.
> Quello che il simulatore ha già mostrato, e quello che non può mostrare: `RESULTS-simulator.md`.

## 0. Avvertenze

1. **Il server di prova non ha autenticazione**: chiunque sia sulla stessa rete può mandargli file. Usarlo SOLO
   sulla rete di casa, sul vostro router o su un hotspot vostro, MAI su una rete pubblica o condivisa. Fermarlo
   con Ctrl+C a fine prova.
2. **Hotspot di Windows (prova 4)**: accenderlo può staccare il PC dalla rete di casa. Cadono la sessione SSH
   verso il Mac e la sessione di Claude su questo PC. Farla per ultima.
3. **Avviare l'app dall'icona**, non con Run di Xcode: con il debugger attaccato iOS non sospende l'app e le
   prove in background non valgono. Dopo l'installazione: Stop in Xcode (⌘.), poi icona.
4. **Prima di ogni prova**: «Prova connessione» con l'app in primo piano. La prima volta iOS chiede di
   «trovare dispositivi sulla rete locale»: **Consenti**. Se l'hai negato: Impostazioni → Privacy e sicurezza
   → Rete locale → CutMan Prova.
5. **Firewall**: la prima volta Windows chiede il permesso per Python: «Reti private» sì. Il Mac può chiedere
   «Consentire connessioni in entrata?»: Consenti.
6. La build del Personal Team **scade dopo 7 giorni**: poi si reinstalla da Xcode.
7. La regia su Windows può avere più IP: va bene quello `192.168.x.x` (il `172.x` è una scheda virtuale).

## 1. Preparazione

### 1.1 Server

Il certificato si crea al primo avvio in `spike/server/` (fuori da git) e resta lo stesso: il pin non cambia
tra un avvio e l'altro. Su un altro computer il pin è diverso. Una cartella `--dir` nuova per ogni prova.

- **Mac**: `cd ~/dev/cutman-ai_mobile && ~/.local/bin/uv run spike/server/spike_server.py --port 8711 --dir ~/dev/spike-out/P1a`
- **Windows** (nel repo): `uv run spike\server\spike_server.py --port 8711 --dir C:\spike-out\P1a`
- Opzioni di prova: `--no-keepalive` (ogni pezzo apre una connessione TLS nuova, quindi una sfida nuova
  dell'impronta) e `--throttle-mbps N` (ogni connessione al massimo N MB/s, per far durare l'invio).
- Il server stampa pin, IP, nome `.local` e la riga `cutmanprova://IP:8711?pin=…`.
- Prova del server da solo: `uv run spike/server/spike_server.py --selftest` → `SELFTEST OK`.

### 1.2 Installare l'app sull'iPhone (Mac, Xcode 26.3)

1. Terminale sul Mac: `cd ~/dev/cutman-ai_mobile && git pull --ff-only && cd spike/app && ~/tools/xcodegen/xcodegen/bin/xcodegen generate && open CutmanSpike.xcodeproj`
2. Xcode → target **CutmanSpike** → Signing & Capabilities → Team: **il tuo Personal Team**. Bundle id
   `com.artiomivanov.cutmanai.spike` (già impostato).
3. iPhone collegato **col cavo** (la prima volta serve). Sull'iPhone: «Autorizza questo computer?» →
   **Autorizza** + codice.
4. **Modalità sviluppatore**: Impostazioni → Privacy e sicurezza → Modalità sviluppatore → attiva → riavvio
   → conferma. Compare solo dopo che l'iPhone è stato visto da Xcode almeno una volta.
5. Xcode: destinazione = il tuo iPhone, ⌘R. La prima volta «Preparing iPhone for development» può durare
   alcuni minuti.
6. Sull'iPhone: Impostazioni → Generali → **VPN e gestione dispositivi** → «Apple Development: …» →
   **Autorizza**. Poi di nuovo ⌘R.
7. ⌘. in Xcode, poi apri «CutMan Prova» dall'icona.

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
`waiting_connectivity`, `resume_plan` («Riprendi»: quanti pezzi mancano e quanti si rimandano).

Mentre prepara i pezzi (scritta «Preparazione»: circa un minuto per 2 GB) l'app tiene lo schermo acceso:
finché non compaiono gli `enqueued` / `task_sending` non c'è ancora niente in coda, e bloccare lo schermo
in quel momento sospende solo la preparazione.

## 2. Le prove

Valori di partenza: pezzi da 64 MB, se non è indicato altro. A fine invio l'app chiede da sola lo stato al
server; altrimenti «Verifica sul server» sull'invio. **Riuscita** vuol dire sempre: il server stampa
`UPLOAD … COMPLETE, sha256 OK` e l'app mostra `Server: complete`.

### Prova 1 — Certificato autofirmato con l'app sospesa (rischio 1)

Server con `--no-keepalive --throttle-mbps 1`: ogni pezzo apre una connessione nuova, e iOS deve chiedere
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

Server normale (senza opzioni). Servono 2 GB liberi sul telefono. Fai ogni prova con pezzi da **16, 64 e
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
  - P2c: completo; annotare se è ripartito da solo (nel registro `waiting_connectivity` o `part_failed` con
    il codice) o se è servito «Riprendi».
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
2. **P3b, l'IP della regia cambia davvero**: «Genera e invia», poi sul Mac cambia IP senza toccare l'app (Wi-Fi
   → Dettagli → TCP/IP → Configura IPv4 manualmente, un indirizzo libero della stessa rete; oppure passa il Mac
   su un'altra rete). Aspetta 2 minuti e annota cosa succede nel registro. Poi nell'app «Cambia indirizzo e
   rimetti in coda» con il nuovo IP. Alla fine rimetti il Mac com'era.
3. **P3c, `.local`**: indirizzo = nome `.local`, «Prova connessione», poi un invio da 100 MB. Una volta con il
   server sul Mac e una con il server su Windows. Il nome di questo PC (`Artiom_PC_1`) ha un trattino basso:
   può non risolversi, ed è proprio ciò che va misurato.

- **Da raccogliere**: registro (`address_changed`, `resume_plan`), `events.csv` (gli IP dei client mostrano da
  dove arriva ogni pezzo), screenshot dei messaggi della prova di connessione.
- **Riuscita**: P3a e P3b complete, con il tempo perso annotato. P3c: per ogni sistema «funziona» o «non
  funziona», con il messaggio.
- **Se fallisce**: i pezzi si rimettono in coda alla riapertura, e alla serata IP fisso sul router.

### Prova 4 — Hotspot senza internet (rischio 4, solo a mano)

Non c'è codice nuovo: si usa lo stesso server e lo stesso invio da 500 MB. **Farla per ultima** (avvertenza 2).

1. **P4a, Windows**: stacca il PC da internet (Wi-Fi di casa scollegato, cavo staccato). Impostazioni → Rete
   e Internet → Hotspot mobile → **attiva**. Si accende? Screenshot. Se sì: iPhone sull'hotspot; server su
   Windows; l'IP del PC sull'hotspot di solito è `192.168.137.1`; «Prova connessione» e invio da 500 MB.
2. **P4b, Mac**: Impostazioni di Sistema → Generali → Condivisione → Condivisione Internet (condividi da
   un'interfaccia senza internet, verso Wi-Fi). Si accende? Se sì: iPhone collegato, server sul Mac (IP di
   solito `192.168.2.1`), stessa prova. Spegnendola il Mac torna sul Wi-Fi di casa.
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
  «max N parts at once»), `events.csv`, i tre registri, screenshot del Task Manager.
- **Riuscita**: tre invii completi e sha256 OK; numeri annotati, cioè velocità di ciascuno, totale, confronto
  con il riferimento; la pagina della regia ancora usabile.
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
