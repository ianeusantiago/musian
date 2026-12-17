# Musian

Musian é um app Android de produção musical (estilo DAW de bolso): um motor de
áudio em C++20 de baixa latência (Oboe) controlado por uma interface em Flutter.
A timeline é inspirada no GarageBand, com visual claro inspirado no Nitrous —
fundo branco, trilhas em tons pastel e um playhead roxo "ao vivo".

## Requisitos

- Flutter 3.50.x (Dart incluso)
- Android SDK (Android 10+ / API 29+, arm64 no dispositivo)
- Android NDK **27.0.12077973**
- CMake **≥ 3.22** (CMake 4 funciona via política mínima) e Ninja
- Um compilador C++20 para o build do motor no host (clang ou gcc)

> O **primeiro configure precisa de rede**: o CMake baixa via FetchContent
> dr_libs, r8brain, Oboe 1.9.3 e GoogleTest.

## Motor (host): build e testes

```sh
cmake -S engine -B build/engine -G Ninja
cmake --build build/engine
ctest --test-dir build/engine --output-on-failure
```

(No Windows com llvm-mingw, acrescente
`-DCMAKE_CXX_COMPILER=clang++ -DCMAKE_C_COMPILER=clang` ao primeiro comando.)

## App

Com um aparelho Android 10+ arm64 conectado e a depuração USB ativada:

```sh
cd app && flutter run --release
```

Testes e análise: `cd app && flutter analyze && flutter test`.

### Windows (desktop)

Requisitos: Visual Studio 2022 Build Tools (carga "Desenvolvimento para desktop com C++") e o **Modo de Desenvolvedor** do Windows ativado (necessário para os symlinks dos plugins do Flutter).

```sh
cd app && flutter run -d windows
flutter build windows --release   # saída em build/windows/x64/runner/Release
```

O build compila o motor como `musian_engine.dll` (WASAPI) e o copia para junto do `.exe`.

## Formatos suportados

- Importação: **WAV, FLAC e MP3**
- Taxa de amostragem do projeto: **48 kHz** (arquivos em outras taxas são reamostrados)

## Limitações conhecidas

- Não é possível remover trilhas (`remove_track` ainda não existe).
- Ainda não há salvar/abrir projeto.

## Roadmap

| Plano | Tema | Status |
|-------|------|--------|
| 01 | Fundação: motor C++, dispositivo Oboe, timeline Flutter | Concluído |
| 02 | Edição de sample (stretch/pitch com Rubber Band, chop) | Planejado |
| 03 | Pads + sequenciador + 808 + piano roll | Planejado |
| 04 | Gravação de voz + compensação de latência | Planejado |
| 05 | Mixer + plugins | Planejado |
| 06 | Projeto `.nproj` + exportação + compartilhamento | Planejado |
| 07 | Polimento visual Nitrous | Planejado |
