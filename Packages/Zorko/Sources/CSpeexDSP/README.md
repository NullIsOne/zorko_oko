# SpeexDSP (vendored)

Эхоподавление (`mdf.c`, акустический эхокомпенсатор MDF) и подавление остаточного эха (`preprocess.c`).
Исходники без изменений из https://github.com/xiph/speexdsp, тег `SpeexDSP-1.2.1`
(коммит 1b28a0f61bc31162979e1f26f3981fc3637095c8). Взяты только файлы эхоподавления и препроцессора,
БПФ — встроенный `smallft` (`USE_SMALLFT`). `include/speex/speexdsp_config_types.h` записан вручную вместо файла,
который генерирует configure. Сборка: `FLOATING_POINT`, `USE_SMALLFT`, `EXPORT=` (Package.swift).
Лицензия BSD-3-Clause — `COPYING`.
