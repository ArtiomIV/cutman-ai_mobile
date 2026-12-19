# M0 — Risultati sull'iPhone vero (T16.2), notte 18→19/12/2026

iPhone di Artiom: iPhone 16 Pro Max (iPhone17,2), **iOS 27.2.1**. Mac: MacBook Pro Intel, **Xcode 26.3**,
Personal Team (firma valida 7 giorni). App «CutMan Prova» (`spike/app`), server `spike/server/spike_server.py`
sul Mac (192.168.1.12) o su Windows (hotspot). Wi-Fi di casa. Registri dell'app copiati dal telefono con
`xcrun devicectl device copy from … Documents/spike-events.csv`.

## Esiti

| Prova | Esito | Numeri e note |
|---|---|---|
| Xcode 26.3 su iOS 27 | **OK** | Modalità sviluppatore + servizi DDI disponibili; installazione da Xcode riuscita (la firma da SSH no: portachiavi bloccato fuori dalla sessione grafica → si lancia da Xcode, anche via AppleScript) |
| **P1a/P1b** certificato autofirmato con l'app sospesa (rischio 1) | **OK** | 2 GB, pezzi 16 MB, server senza keep-alive a 1 MB/s: 128/128 pezzi, sha256 OK, 135 handshake TLS 0 falliti. Schermo bloccato, poi Fotocamera in primo piano mentre Artiom registrava. **118 sfide TLS risposte con l'app in `background`**; 49 `resumed_after_gap`, 112 `bg_events_launch` |
| **P1c** processo terminato (exit) | **OK** | 1 GB: 64/64, sha256 OK, 94 handshake ok. Exit alle 01:00:17Z, **iOS riavvia l'app da solo dopo 15 s** (launch nuovo, non dell'utente), 92 sfide in background |
| P2 2 GB a pezzi | OK | coperta da P1a (2 GB / 16 MB) e P2c (2 GB / 64 MB) |
| **P2c** Wi-Fi spento 30 s e riacceso | **OK, ripartito da solo** | 2 GB / 64 MB a 2 MB/s per connessione: 6 pezzi a metà persi (server `ABORTED … TimeoutError`), al ritorno del Wi-Fi iOS riapre 6 connessioni e **rimanda da solo** i pezzi interrotti: nel registro dell'app **0 `part_failed`, 0 `resume_plan`**, 32 task_sending = 32 part_ok. 32/32, sha256 OK |
| **P2d** chiusura forzata dall'utente | **OK** | (100 MB / 16 MB) 6 pezzi in volo chiusi di colpo; alla riapertura `part_failed … -999 (background task cancelled: user force-quit the app)`; «Riprendi»: stato dal server 1/7, rimanda **solo i 6 mancanti**, nessun pezzo doppio. 5 «Riprendi» di fila: dal 2° `alive 6, resend 0` |
| P3 indirizzo che cambia, `.local` | **non fatta** | nell'app vera il QR porta più indirizzi (T16.21) e l'app prova i successivi; da provare lì |
| **P4a** hotspot del PC Windows | **OK** | PC ancora sul Wi-Fi di casa (Claude lavora dal PC); iPhone sull'hotspot, server legato a 192.168.137.1: 500 MB in 15,6 s = **33,7 MB/s**, sha256 OK. Il caso «PC senza internet» non provato |
| P4b Mac / P4c PC sull'hotspot dell'iPhone | **cancellate** (Artiom): bastava sapere che l'hotspot funziona |
| P5 tre telefoni | **non fatta**: un solo iPhone → T16.16 |
| **P6** video HDR | **OK** | Originale (`original resource com.apple.quicktime-movie`, non copia), 402 MB in 19 s = 21 MB/s, sha256 identico. File: **ProRes HQ** 1080p30, `yuv422p10le`, HLG (`arib-std-b67`), BT.2020. Niente Dolby Vision (normale per ProRes; HEVC non provato). Colori del reel non confrontati |

## Cosa entra nell'app vera (T16.13 e regole della serata)

1. **Invio in background con URLSession background: SI FA.** Il pin del certificato autofirmato regge con
   l'app sospesa, terminata dal sistema, schermo bloccato e un'altra app (Fotocamera) davanti. Niente
   certificato da installare sul telefono.
2. **`-997` con HTTP 200 non è un fallimento**: in P1a 5 pezzi registrati `part_failed -997` erano arrivati
   al server. Dopo un errore o un risveglio l'app chiede lo stato alla regia e rimanda solo ciò che manca
   (PROTOCOL § 1).
3. **Wi-Fi che cade: lo gestisce iOS** dentro la sessione in background; l'app non vede nemmeno l'errore.
4. **Chiusura forzata: i task muoiono** (regola di iOS); alla riapertura stato dalla regia + rinvio dei
   mancanti. «Riprendi» doppio non deve creare doppioni (spike già corretto).
5. **Prima richiesta e permesso «rete locale»**: la prima prova di connessione è fallita `-1009` mentre iOS
   mostrava la richiesta; dopo «Consenti» OK. L'app vera ha già il testo «Consenti "Rete locale"».
6. **Regole per i videomaker**: **ProRes spento** (22 MB/s per 1080p; 4K ≈ 6 GB/min, troppo per il Wi-Fi
   della serata) e **HDR spento** finché il reel non converte i colori (ARCHITETTURA § 8).
7. Hotspot del PC: velocità ottima (33,7 MB/s); in T16.21 resta da provare il PC **senza** internet e il
   firewall di Windows sul profilo dell'hotspot.

## App vera (CutManAI 0.1.0, invio in primo piano), stessa notte

- QR dalla regia vera su Windows (progetto Martellago, codice b58c277), abbinamento con le 4 cifre, CAM1,
  sessione Secure Enclave: OK. `IMG_7872.MOV` 77 MB in 2 pezzi in ~3 s → `CAM1_IMG_7872.MOV`, analisi →
  revisione con 2 clip.
- Chiudendo l'app i video restano in coda (atteso: solo primo piano finché non c'è T16.13).
- **Difetto**: «Scollega» dal telefono era solo locale → la regia teneva CAM1 e il ricollegamento diventava
  CAM2, CAM3… Server corretto (`DELETE /m/v1/me`, contratto v1.1, cutman-ai 2c8ac95); app da fare (§ 11).

## Dati

Registri e terminali: Mac `~/dev/spike-out/{P1a,P1c,P2c,P2d,P6}-terminal.txt`, `…-app/spike-events.csv`;
Windows `scratchpad/P4a-terminal.txt`. File di prova ancora da cancellare: 5,5 GB sul Mac
(`~/dev/spike-out`), 501 MB su Windows (`C:\spike-out`).
