# P2.9.5.2.4 - Bridge Multi-Car + Metadata Safety

Questa patch completa il routing multi-auto del bridge AiM.

## Cambi principali

- Il programma Windows usa una sola **Bridge Key** cifrata con DPAPI, non una Device Key per vettura.
- Ogni XRK passa prima da `/api/connected/bridge-resolve`.
- Solo `resolved + safe_to_ingest=true` può proseguire.
- L'Official Ingest usa `/api/connected/bridge-ingest`, che **riesegue il resolver sul server** prima della scrittura.
- Il server scrive la sessione sulla `resolved_car_id`, quindi supporta anche logger spostati tra vetture con `assignment_history`.
- Idempotenza Bridge a livello team per `external_batch_id`/SHA-256: lo stesso XRK non può essere re-instradato su un'altra auto in seguito.
- `needs_mapping`, `conflict` e `blocked` non creano sessioni né ore e vengono ritentati periodicamente dopo una modifica della configurazione.
- I file già presenti nella baseline restano ignorati.

## Metadata Safety date AiM

Il parser non usa più l'interpretazione automatica JavaScript per date numeriche:

- `19/04/2026` -> DMY validato
- `11/15/2025` -> MDY validato
- `2026-04-19` -> YMD validato
- `05/06/2026` -> **ambiguo, import automatico bloccato**
- date calendario impossibili -> bloccate
- fallback `file_mtime` -> diagnostica soltanto, non Official Ingest

La Production Import Policy richiede ora `metadata.date_validation.official_ingest_ready=true`.
La stessa regola viene verificata di nuovo nell'endpoint e nell'RPC server.

## Sicurezza server

`ingest_connected_session_routed_internal()` non è eseguibile da `anon`/`authenticated`.
L'unico ingresso client è `ingest_connected_session_from_bridge()`, che richiede Bridge Key valida, resolver `resolved`, logger autorizzato, authority `external_logger`, metadata date validato e Production Import Policy `ready`.

## Windows esistente

`UPGRADE_MULTICAR.bat` migra l'installazione P2.9.5.1.1:

- conserva cartella monitorata, state e baseline;
- chiede la Bridge Key;
- salva `bridge-key.dpapi`;
- rimuove la Device Key dall'uso attivo (il vecchio secret viene rinominato `.legacy`);
- lascia il bridge fermo dopo l'upgrade per il collaudo controllato.

Le migration risultano già applicate sul database live.
