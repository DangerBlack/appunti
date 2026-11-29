# Privacy policy

*Last updated: 29 November 2026* · [Italiano più sotto](#informativa-sulla-privacy)

Appunti is developed by Daniele Baschieri as free and open-source software.
This policy covers the Appunti apps for Android and iOS (`org.appunti.app`).

## Summary

Appunti records and transcribes lectures **on your device**. Recordings and
transcripts never leave the device unless you choose to share them (or, on
Android, turn on the optional AI features). There are no accounts, ads,
analytics or trackers, and the developer collects no personal data.

## What the app accesses

- **Microphone.** Used only while you are recording a lecture. On Android a
  notification is shown for the whole recording; on iOS the system shows its
  microphone indicator.
- **Audio files you import.** Only the file you pick or share with the app.
- **Notifications.** On Android, to show recording and transcription progress;
  on iOS, only to tell you that a transcription is ready (if you allow it).

## Where your data is stored

Everything stays on your device:

- **Android:** in the app's own folder, which other apps cannot read and which
  is excluded from Android cloud backups (deleted when you uninstall the app),
  and a copy of each lecture's audio, transcript and AI documents in
  `Documents/Appunti/`, so they survive uninstalling the app. Like any file
  there, it is visible to file managers, to apps you have allowed to access your
  files and to any backup or sync service you use.
- **iOS:** inside the app's container. Each lecture's audio and transcript are
  in the Files app under *On My iPhone › Appunti*. They are included in your
  iCloud or computer backups like other app data (the speech model is not), and
  they are deleted when you delete the app: move them elsewhere first if you
  want to keep them.

In the app you can remove a lecture from the list; on Android you can also
delete its audio, on iOS delete it together with all its files. Any remaining
files can be deleted from the file manager or the Files app.

## Network connections

- **Speech model download.** The app downloads the speech recognition model
  (about 670 MB) once. On iOS it asks before downloading. The files are served
  from the developer's download server, hosted on Cubbit cloud object storage.
  Like any web server, it receives your IP address and the names of the files
  requested; no personal data or recordings are sent. The developer does not
  keep logs of these downloads and does not use this information to identify or
  track anyone.
- **Optional AI features (Android only, off by default).** If you configure an
  AI server in Settings (endpoint, API key, model), the transcript of the
  lecture you choose is sent to **that server** when you ask for a summary or a
  cleaned-up text. The developer does not operate or see that server; its own
  privacy policy applies. The API key is stored only on your phone.
- **Sharing and export.** When you share or export a transcript or recording,
  it goes to the app you pick, under that app's policy.

The developer does not collect, receive, sell or share any personal data.

## Children

Appunti is not directed at children under 13.

## Changes and contact

Changes to this policy are published at this address and in the app's source
repository. For questions about privacy, write to <privacy@512b.it>. For other
questions or to report a problem, write to <staff@512b.it> or open an issue at
<https://github.com/DangerBlack/appunti/issues>.

---

# Informativa sulla privacy

*Ultimo aggiornamento: 29 novembre 2026*

Appunti è sviluppata da Daniele Baschieri come software libero e open source.
Questa informativa riguarda le app Appunti per Android e iOS (`org.appunti.app`).

## In breve

Appunti registra e trascrive le lezioni **sul tuo dispositivo**. Registrazioni
e trascrizioni non escono mai dal dispositivo, a meno che tu non decida di
condividerle (o, su Android, di attivare le funzioni AI facoltative). Niente
account, pubblicità, statistiche o tracciamento: lo sviluppatore non raccoglie
dati personali.

## A cosa accede l'app

- **Microfono.** Solo mentre registri una lezione. Su Android per tutta la
  registrazione viene mostrata una notifica; su iOS il sistema mostra il suo
  indicatore del microfono.
- **File audio importati.** Solo il file che scegli o condividi con l'app.
- **Notifiche.** Su Android, per mostrare l'avanzamento di registrazione e
  trascrizione; su iOS, solo per avvisarti che una trascrizione è pronta (se lo
  consenti).

## Dove sono salvati i dati

Tutto resta sul dispositivo:

- **Android:** nella cartella dell'app, che le altre app non possono leggere ed
  esclusa dai backup cloud di Android (si cancella disinstallando l'app), e in
  una copia dell'audio, della trascrizione e dei documenti AI di ogni lezione in
  `Documenti/Appunti/`, così sopravvivono alla disinstallazione. Come ogni file
  lì, è visibile ai file manager, alle app a cui hai dato accesso ai file e agli
  eventuali servizi di backup o sincronizzazione che usi.
- **iOS:** nello spazio dell'app. Audio e trascrizione di ogni lezione sono
  nell'app File, in *Sul mio iPhone › Appunti*. Sono inclusi nei backup iCloud o
  sul computer come gli altri dati delle app (il modello vocale no) e vengono
  cancellati quando elimini l'app: se vuoi conservarli, spostali prima altrove.

Nell'app puoi togliere una lezione dall'elenco; su Android puoi anche eliminarne
l'audio, su iOS eliminarla insieme a tutti i suoi file. I file rimasti si possono
eliminare dal file manager o dall'app File.

## Connessioni di rete

- **Download del modello vocale.** L'app scarica una volta sola il modello di
  riconoscimento vocale (circa 670 MB). Su iOS chiede prima di scaricarlo. I
  file arrivano dal server di download dello sviluppatore, ospitato sullo
  storage cloud di Cubbit. Come ogni server web, riceve il tuo indirizzo IP e i
  nomi dei file richiesti; non vengono inviati dati personali né registrazioni.
  Lo sviluppatore non conserva registri di questi download e non usa queste
  informazioni per identificare o tracciare nessuno.
- **Funzioni AI facoltative (solo Android, disattivate di default).** Se
  configuri un server AI nelle Impostazioni (indirizzo, chiave API, modello), la
  trascrizione della lezione scelta viene inviata **a quel server** quando chiedi
  un riassunto o un testo sistemato. Lo sviluppatore non gestisce né vede quel
  server: vale la sua informativa. La chiave API resta solo sul telefono.
- **Condivisione ed esportazione.** Quando condividi o esporti una
  trascrizione o una registrazione, va all'app che scegli, secondo le sue
  regole.

Lo sviluppatore non raccoglie, riceve, vende né condivide dati personali.

## Minori

Appunti non è rivolta a bambini sotto i 13 anni.

## Modifiche e contatti

Le modifiche a questa informativa sono pubblicate a questo indirizzo e nel
repository del codice sorgente. Per domande sulla privacy scrivi a
<privacy@512b.it>. Per altre domande o per segnalare un problema scrivi a
<staff@512b.it> oppure apri una segnalazione su
<https://github.com/DangerBlack/appunti/issues>.
