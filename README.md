# Musian

Musian é uma DAW pessoal para **Windows** (inspirada no FL Studio): um motor de
áudio em C++20 de baixa latência (WASAPI) controlado por uma interface desktop em
Flutter. Só desktop — a versão mobile foi descontinuada.

## Requisitos

- Windows 10/11 com o **Modo de Desenvolvedor** ativado (symlinks dos plugins do Flutter)
- Flutter 3.50.x (Dart incluso)
- Visual Studio 2022 Build Tools (carga "Desenvolvimento para desktop com C++")
- CMake **≥ 3.22** e Ninja

> O **primeiro configure precisa de rede**: o CMake baixa via FetchContent
> dr_libs, r8brain e GoogleTest.

## Motor: build e testes

```sh
cmake -S engine -B build/engine -G Ninja
cmake --build build/engine
ctest --test-dir build/engine --output-on-failure
```

(Com llvm-mingw, acrescente `-DCMAKE_CXX_COMPILER=clang++ -DCMAKE_C_COMPILER=clang` ao primeiro comando.)

## App

```sh
cd app
flutter run -d windows
flutter build windows --release   # saída em build/windows/x64/runner/Release
```

O build do app compila o motor via CMake como `musian_engine.dll` (WASAPI) e o copia para junto do `.exe`.

Testes e análise: `cd app && flutter analyze && flutter test`.

## Formatos suportados

- Importação: **WAV, FLAC e MP3**
- Taxa de amostragem do projeto: **48 kHz** (arquivos em outras taxas são reamostrados)

## Limitações conhecidas

- Não é possível remover trilhas (`remove_track` ainda não existe).
- Ainda não há salvar/abrir projeto.

## Roadmap

| Plano | Tema | Status |
|-------|------|--------|
| 01 | Fundação: motor C++, dispositivo WASAPI, timeline Flutter | Concluído |
| 02 | Edição de sample (stretch/pitch com Rubber Band, chop) | Planejado |
| 03 | Pads + sequenciador + 808 + piano roll | Planejado |
| 04 | Gravação de voz + compensação de latência | Planejado |
| 05 | Mixer + plugins | Planejado |
| 06 | Projeto `.nproj` + exportação + compartilhamento | Planejado |
| 07 | Polimento visual Nitrous | Planejado |
