# Správca úloh pre macOS

Natívny správca procesov pre macOS (SwiftUI) vo vzhľade Správcu úloh z Windows 11.

- **Procesy**: aplikácie, procesy na pozadí a systémové procesy, zoskupené podľa aplikácie; CPU, pamäť, disk, sieť a GPU
- **Výkon**: grafy procesora (aj po jadrách), pamäte, diskov, siete a GPU
- **Aplikácie pri spustení**, **Používatelia**, **Podrobnosti**, **Služby** (launchd)
- ukončenie úlohy, vynútené ukončenie, pozastavenie, režim efektivity
- svetlý a tmavý motív, rozhranie v slovenčine

Pri triedení podľa názvu sú procesy v skupinách, pri triedení podľa záťaže v jednom zozname od najťažšieho.

## Zostavenie

Treba macOS 14 alebo novší a Command Line Tools (`xcode-select --install`). Xcode netreba.

```bash
./build.sh
open "build/Správca úloh.app"
```

Skript používa SDK macOS 26, ak je nainštalované. SDK 27 potrebuje na zostavenie SwiftUI plný Xcode.

## Režim správcu

Bez práv správcu macOS neposkytne údaje o `kernel_task` ani presnú pamäť, disk a vlákna cudzích procesov.
Tlačidlo **Režim správcu** vyžiada overenie v systémovom okne a spustí pomocníka s právami roota.

- Appka heslo nikdy nevidí, zadáva sa do okna macOS.
- Netreba nič nastavovať. Kto má Touch ID pre `sudo` už povolené, overí sa odtlačkom, inak sa použije okno s heslom.
- Nič sa natrvalo neinštaluje. Dočasná kópia v `/private/var/root` sa zmaže, keď pomocník skončí spolu s appkou.
- Pomocník sa pripája k appke cez súkromný socket, obe strany si overia druhú a prijíma iba tri príkazy: meranie, signál procesu a režim efektivity.

## Obmedzenia

- 100 % CPU znamená celý procesor (ako vo Windows), nie jedno jadro ako v Monitore aktivity.
- Bez režimu správcu je pamäť cudzích procesov približná (RSS) a ich disk sa nezobrazuje.
- Appka nie je notarizovaná, je určená na vlastné zostavenie.

## Kontrola

```bash
"build/Správca úloh.app/Contents/MacOS/SpravcaUloh" --selftest   # komunikácia a poistky pomocníka
"build/Správca úloh.app/Contents/MacOS/SpravcaUloh" --dump       # textový výpis meraní
```

## Licencia

[MIT](LICENSE)

Windows je ochranná známka spoločnosti Microsoft. Projekt s ňou nie je nijako spojený.
