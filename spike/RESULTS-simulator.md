# M0 — Risultati sul simulatore (T16.2)

> 2026-12-18 · Mac di sviluppo (Intel, macOS 15.7, Xcode 26.3), simulatore **iPhone 17, iOS 26.3.1**, server di
> prova sullo stesso Mac. Si rifà con un comando da Windows: `spike/sim-scenarios.sh` (stampa PASS/FAIL e
> le righe di prova; i log restano sul Mac in `~/dev/logs/spike/<run>/`).
> **Il simulatore non è un iPhone.** Gira sul Mac, con la rete del Mac, non blocca lo schermo e non ha il
> permesso «rete locale». Sospende l'app in background, ma con le regole e i tempi del simulatore. Questi
> risultati dicono che la logica dell'app e del server funziona; i rischi del § 9 si misurano sul telefono
> (`CHECKLIST.md`).

## Prove

| Prova | Risultato | Note |
|---|---|---|
| Build simulatore e `generic/platform=iOS` (firma spenta) | OK | 0 warning nel codice dello spike (resta quello di `appintentsmetadataprocessor`, di Xcode) |
| Server `--selftest`, Windows e Mac | OK | 25 controlli: TLS ≥ 1.2, pin, pezzi in disordine e doppi, lo stesso pezzo su 2 connessioni insieme, 3 connessioni insieme, hash sbagliato, sha256 finale, nessun file temporaneo rimasto; dopo la revisione anche: al massimo 10 000 pezzi e coerenti con la dimensione, `size` Infinity o testo → 400, pezzo 10000 → 404, caratteri di controllo tolti dal nome, un caricamento rimasto a metà dell'unione si riunisce al riavvio. Sul Mac Intel serve `cryptography < 49`, come nel server vero |
| **happy**: 400 MiB, pezzi da 64 MiB | OK | 7/7 pezzi, sha256 OK. iOS apre **6 connessioni insieme** (default della sessione in background: `httpMaximumConnectionsPerHost` = 6) e manda **una sfida TLS al delegate per ogni connessione nuova** (6), non per ogni pezzo |
| **wrongpin**: impronta sbagliata | OK | In primo piano: rifiuto, `-999`, nessuna richiesta parte. Nella **sessione in background** (impronta cambiata a metà invio, server senza keep-alive; l'app in quel momento era **in primo piano**, è la sessione a essere «background», non l'app): la sfida rifiutata fa fallire subito il task con `-999`, **iOS non riprova da solo**; il server vede `TLS handshake failed`. Con l'impronta giusta, «Riprendi» completa |
| **background**: un'altra app davanti (Impostazioni), server senza keep-alive, 2 MB/s per connessione | OK | Tutti i 13 pezzi arrivano con l'app dietro. L'app **viene sospesa**: il rilevatore registra pause di 4,5, 7,1 e 3,3 s senza esecuzione. Ogni volta iOS la riprende con `handleEventsForBackgroundURLSession` per consegnare i pezzi finiti, e in quei risvegli l'app risponde alle sfide delle connessioni nuove (`challenge_bg … app background`). **Non isolato**: una sfida è sempre arrivata insieme a un pezzo finito, quindi non si sa se iOS sveglierebbe l'app per la sola sfida. Lo script ora pretende almeno una sfida con l'app in background e almeno un `resumed_after_gap` in background |
| **kill**: `simctl terminate` a metà invio, server senza keep-alive | OK | `nsurlsessiond` tiene i 13 task; quando finiscono i primi pezzi **iOS riavvia l'app in background** (avvio nuovo, `handleEventsForBackgroundURLSession`, «13 tasks alive»), l'app risponde alle sfide delle connessioni nuove e tutto arriva senza toccare l'app (se servisse «Riprendi», lo script ora dà FAIL). È il caso «processo chiuso dal sistema», non la chiusura forzata dell'utente |
| `handleEventsForBackgroundURLSession` chiamato più volte | Corretto nello spike | Nella prova *kill* iOS lo chiama **fino a 5 volte in 7 ms** prima di un solo `urlSessionDidFinishEvents`. La prima versione dello spike teneva un solo completion handler e perdeva gli altri; ora li tiene tutti e li chiama tutti (2, 5, 1 nei log) |
| **cancel**: tutti i task annullati + uscita a metà (come una chiusura forzata), poi «Riprendi» | OK | 6/13 pezzi già arrivati; il server dice 7 mancanti, l'app ne rimanda 7, ogni pezzo accettato **una volta sola**, nessun doppione, sha256 OK. La chiusura forzata vera (scorrere via l'app) col simulatore non si può fare |
| **address**: da `127.0.0.1` all'IP del Mac a metà invio | OK dopo due correzioni | 7 task annullati, stato chiesto al nuovo indirizzo, 7 pezzi rimessi in coda. Con la prima versione del server (un file unico, un pezzo «in scrittura» bloccato) 6 pezzi hanno avuto **409**: il server teneva ancora per circa 1 s le connessioni vecchie annullate. Ora il server scrive **un file per pezzo** (due invii dello stesso pezzo non si toccano) e il 409 non esiste più; il tentativo dell'app su un 409 è stato tolto (codice morto) |
| **local**: il nome `<nome del Mac>.local` | OK | **Non rappresentativo**: il simulatore usa il resolver del Mac, non il Wi-Fi dell'iPhone |
| **remote**: 2 GiB dal simulatore al server su **Windows** (il PC di sviluppo, sulla rete di casa), pezzi da 64 MiB | OK dopo una correzione | 32/32 pezzi, sha256 OK, **18,8 MB/s** (Wi-Fi del Mac → PC sulla rete di casa), 6 pezzi insieme, 8 handshake TLS. Il firewall di Windows ha lasciato passare (c'era già una regola per Python: su un PC nuovo chiederà). Prima correzione: con il file preallocato (`truncate` a 2 GB) **`POST /u` durava 29 s su Windows**, oltre i 15 s dell'app, e non partiva niente. Unire i pezzi e calcolare lo sha256 alla fine: 9,7 s per 2 GB |
| **gallery**: il video più recente della galleria, via PhotoKit, pezzi da 100 KiB | OK | Risorsa originale (`.video`, `com.apple.quicktime-movie`) letta a flusso **in 4 pezzi** (il flusso di PhotoKit attraversa i confini dei pezzi); lo sha256 del file ricevuto è **identico** a quello del video di prova messo nella galleria da `mac-test.sh`. Il ripiego senza permesso (copia del picker, `preferredItemEncoding: .current`) **non è stato provato** |

## Cosa il simulatore NON prova

- Sfida TLS con l'app **sospesa** sul telefono (rischio 1): tempi e limiti con cui iOS sveglia l'app.
- Schermo bloccato e protezione dei file (le parti hanno la protezione «fino al primo sblocco»).
- Wi-Fi staccato e riattaccato; velocità reale sul Wi-Fi; tre telefoni insieme.
- Permesso «rete locale» e nomi `.local` risolti dall'iPhone.
- Chiusura forzata dall'utente (motivo `user force-quit the app` nel registro).
- Se iOS sveglia un'app sospesa per la sola sfida TLS, senza un pezzo finito (vedi la riga *background*).
  Nemmeno la prova 1 sul telefono lo isola: con `--no-keepalive` la connessione nuova (e quindi la sfida)
  parte sempre subito dopo un pezzo finito, che sveglia già l'app per conto suo.
- Video HDR originale dalla galleria (il simulatore non ha video HDR dell'iPhone) e il ripiego con la copia del
  picker, che non è stato provato.
- Installazione da Xcode 26.3 su iOS 27.

## Cosa serve sapere per M1 e T16.13

1. **Un pezzo rimandato mentre il server lo sta ancora ricevendo** su una connessione che sta morendo succede
   davvero, dopo «Cambia indirizzo» e dopo un annullamento. Con un file per pezzo (file temporaneo per
   tentativo, rinominato quando l'hash torna) il caso non esiste più; con un file unico serve una regola
   («occupato, riprova» oppure «vince l'ultimo»).
2. **Su Windows non preallocare con `truncate()`**: per 2 GB ci sono voluti 29 s. CPython allunga il file
   scrivendo gli zeri (probabile causa; il tempo è misurato). L'apertura di un caricamento deve restare
   veloce.
3. **Tutti i completion handler** di `handleEventsForBackgroundURLSession` vanno conservati e chiamati.
4. Il numero di sfide TLS segue le **connessioni**, non i pezzi: con il keep-alive del server, 64 pezzi su 6
   connessioni sono 6 sfide. Il server vero tiene viva una connessione ferma per 10 s (`_KEEP_ALIVE`) e,
   con tutti i pezzi in coda, la richiesta dopo arriva in pochi millisecondi: le connessioni restano, e iOS
   deve svegliare l'app molte meno volte. Sul telefono
   si misura con la prova 1 (senza keep-alive, il caso peggiore) contro la prova 2 (con keep-alive).
