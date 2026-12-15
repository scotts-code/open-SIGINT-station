# Built-in component library

The parts that ship with the app, with where each figure came from. The data is
`Packages/OpenSIGINTKit/Sources/SIGINTProfiles/Resources/component-library.json`;
see [signal-chain-and-calibration.md](signal-chain-and-calibration.md) for how
the library works and how to add to it. Only numbers are taken from the
documents. "Check" means the source is not a datasheet, the sheet was
ambiguous, or a value is a placeholder: see the entry's notes in the app.

Figures read 2026-12-15. 49 entries.

## Coax

| Cable | Loss per 100 m | Source | Revision | Status |
|---|---|---|---|---|
| RG-213/U coax (Belden 8267) | 1.8 dB at 10 MHz, 6.2 dB at 100 MHz, 24.9 dB at 900 MHz | [Belden 8267 Technical Data](https://catalog.belden.com/techdata/en/8267_techdata.pdf) | Revision 0.599, 2026-02-20 | Datasheet |
| RG-8X coax (Belden 9258) | 3.0 dB at 10 MHz, 10.2 dB at 100 MHz, 35.1 dB at 900 MHz | [Belden 9258 Technical Data](https://www.mouser.com/datasheet/3/6/1/9258_techdata.pdf) | Revision 0.514, 2026-02-20 | Datasheet |
| RG-58 coax (Belden 8259) | 4.9 dB at 10 MHz, 17.7 dB at 100 MHz, 69.2 dB at 900 MHz | [Belden 8259 Technical Data](https://www.tme.eu/Document/bb6573b142b7387ea2a6004c64d8ec45/8259.pdf) | Revision 0.532, 2025-09-07 | Datasheet |
| RG-6 75-ohm coax (Belden 1694A) | 2.3 dB at 10 MHz, 6.4 dB at 100 MHz, 20.7 dB at 1 GHz | [Belden 1694A Technical Data](https://lv.mouser.com/datasheet/3/6/1/1694A_techdata.pdf) | Revision 0.716, 2026-05-27 | Datasheet |
| RG-174 coax (Belden 8216) | 10.8 dB at 10 MHz, 27.6 dB at 100 MHz, 101.7 dB at 900 MHz | [Belden 8216 Technical Data](https://www.mouser.lt/datasheet/3/6/1/8216_techdata.pdf) | Revision 0.540, 2026-02-20 | Datasheet |
| LMR-400 coax (Times Microwave) | 4.9 dB at 150 MHz, 12.8 dB at 900 MHz | [LMR-400 data sheet (distributor copy, Fairview Microwave)](https://www.fairviewmicrowave.com/images/productPDF/LMR-400.pdf) | REV 1.3 | Datasheet |
| LMR-240 coax (Times Microwave) | 4.3 dB at 30 MHz, 9.8 dB at 150 MHz, 24.9 dB at 900 MHz | [Times Microwave LMR-240 catalog pages (Mouser copy)](https://www.mouser.com/datasheet/2/18/1/LMR_240-1826522.pdf) | No revision printed | Datasheet |
| LMR-195 coax (Times Microwave) | 14.4 dB at 150 MHz, 36.4 dB at 900 MHz | [LMR-195 data sheet (distributor copy, Fairview Microwave)](https://www.fairviewmicrowave.com/images/productPDF/LMR-195.pdf) | Drawing rev B, ECO-13410, 2024-05-09 | Datasheet |
| LMR-100A coax (Times Microwave) | 29.2 dB at 150 MHz, 74.8 dB at 900 MHz | [LMR-100A PVC data sheet (distributor copy, Fairview Microwave)](https://fairviewmicrowave.com/content/dam/infinite-electronics/product-assets/fairview-microwave/product-datasheets/LMR-100A-PVC-BULK.pdf) | REV 1.1 | Datasheet |
| LMR-600 coax (Times Microwave) | 3.3 dB at 150 MHz, 8.2 dB at 900 MHz | [LMR-600 data sheet (distributor copy, Fairview Microwave)](https://www.fairviewmicrowave.com/images/productPDF/LMR-600.pdf) | Revision not legible (drawing LMR-600B, 2024-05-13) | Datasheet |
| RG-8 low-loss coax (Belden 9913F7) | 2.0 dB at 10 MHz, 4.9 dB at 100 MHz, 15.4 dB at 900 MHz | [Belden 9913F7 Technical Data](https://catalog.belden.com/techdata/EN/9913f7_techdata.pdf) | Revision 0.673, 2026-10-16 | Datasheet |
| Ecoflex 10 coax (SSB) | 1.1 dB at 10 MHz, 3.8 dB at 100 MHz, 13.5 dB at 1 GHz | [SSB Ecoflex 10 FRNC data sheet (6080F)](https://www.ssb.de/shop/download/Kabel/ENG/6080F%20ENG.pdf) | No revision printed | Datasheet |
| Aircell 7 coax (SSB) | 2.2 dB at 10 MHz, 6.3 dB at 100 MHz, 21.5 dB at 1 GHz | [SSB Aircell 7 data sheet (dealer copy)](https://www.haje.nl/pub/pdf/coax/DB_Aircell7_UK.pdf) | No revision printed | Datasheet |
| RG-316 coax (Fairview Microwave) | 36.1 dB at 100 MHz, 124.7 dB at 1 GHz | [Fairview RG316 data sheet](https://fairviewmicrowave.com/content/dam/infinite-electronics/product-assets/fairview-microwave/product-datasheets/RG316.pdf) | REV 1.5 | Check |

## Preamps (LNAs)

| Part | Key figures | Source | Revision | Status |
|---|---|---|---|---|
| SAWbird+ ADS-B (1090 MHz channel) | +34 dB; NF 0.8 dB; 1.086 GHz-1.094 GHz | [Nooelec SAWbird+ ADS-B datasheet](https://www.nooelec.com/store/downloads/dl/file/id/116/product/347/sawbird_ads_b_datasheet_revision_1.pdf) | Revision 1, 2023-09-28 | Datasheet |
| SAWbird+ ADS-B (978 MHz UAT channel) | +35 dB; NF 0.8 dB; 970.5 MHz-985.5 MHz | [Nooelec SAWbird+ ADS-B datasheet](https://www.nooelec.com/store/downloads/dl/file/id/116/product/347/sawbird_ads_b_datasheet_revision_1.pdf) | Revision 1, 2023-09-28 | Datasheet |
| SAWbird+ NOAA (137 MHz) | +41 dB; NF 1.1 dB; 136.2 MHz-138.8 MHz | [Nooelec SAWbird+ NOAA datasheet](https://www.nooelec.com/store/downloads/dl/file/id/112/product/308/sawbird_noaa_datasheet_revision_1.pdf) | Revision 1, 2022-06-29 | Datasheet |
| SAWbird+ H1 (1420 MHz hydrogen line) | +40 dB; NF 0.8 dB; 1.376 GHz-1.441 GHz | [Nooelec SAWbird+ H1 datasheet](https://www.nooelec.com/store/downloads/dl/file/id/97/product/322/sawbird_h1_datasheet_revision_1.pdf) | Revision 1, 2019-12-10 | Datasheet |
| SAWbird+ GOES (1688 MHz) | +30 dB; 1.648 GHz-1.728 GHz | [Nooelec SAWbird+ GOES product page](https://nooelec.com/store/sawbird-plus-goes.html) |  | Check |
| SAWbird+ iO (1542 MHz Inmarsat) | +30 dB; 1.512 GHz-1.572 GHz | [Nooelec SAWbird+ iO product page](https://www.nooelec.com/store/sawbird-plus-io.html) |  | Check |
| LaNA wideband LNA (20-4000 MHz) | +20 dB; NF 0.9 dB; 2DC-4 GHz | [Nooelec LaNA datasheet](https://www.nooelec.com/datasheets/100812) | Revision 1, 2019-09-30 | Datasheet |
| LaNA WB wideband LNA (300-8000 MHz) | +19 dB; NF 1.6 dB; 30DC-8 GHz | [Nooelec LaNA WB datasheet](https://www.nooelec.com/store/downloads/dl/file/id/118/product/350/lana_wb_datasheet_revision_1.pdf) | Revision 1, 2023-09-19 | Datasheet |
| HF LaNA (50 kHz-150 MHz) | +20 dB; NF 2.5 dB; 0.05 MHz-150 MHz | [Nooelec HF LaNA datasheet](https://www.nooelec.com/datasheets/100838) | Revision 1, 2022-06-27 | Datasheet |
| RTL-SDR Blog wideband LNA | +18.7 dB; NF 0.6 dB; 5DC-4 GHz | [RTL-SDR Blog product announcement](https://www.rtl-sdr.com/new-products-in-our-store-wideband-lna-spare-metal-v3-enclosures/) | Posted 2018-09-04 | Check |
| RTL-SDR Blog 1090 MHz ADS-B LNA | +27 dB; NF 1 dB; 1.08 GHz-1.1 GHz | [RTL-SDR Blog product announcement](https://www.rtl-sdr.com/new-product-rtl-sdr-blog-1090-mhz-ads-b-lna/) | Posted 2018-02-08 | Check |
| Uputronics ADS-B 1090 MHz filtered preamp | +14 dB; NF 0.75 dB; 1.08 GHz-1.1 GHz | [Distributor product page (Core Electronics)](https://core-electronics.com.au/ads-b-1090mhz-filtered-preamplifier.html) |  | Check |
| Mini-Circuits ZX60-P33ULN+ LNA (0.4-3 GHz) | +19 dB; NF 0.38 dB; 40DC-3 GHz | [Mini-Circuits ZX60-P33ULN+ datasheet](https://www.minicircuits.com/pdfs/ZX60-P33ULN+.pdf) | REV. C, ECO-016369 | Datasheet |
| Mini-Circuits ZX60-33LN+ LNA (50-3000 MHz) | +18.8 dB; NF 1.1 dB; 5DC-3 GHz | [Mini-Circuits ZX60-33LN+ datasheet](https://www.minicircuits.com/pdfs/ZX60-33LN+.pdf) | REV. C | Datasheet |
| Mini-Circuits ZFL-500LN+ LNA (0.1-500 MHz) | +24 dB; NF 2.9 dB; 0.1 MHz-500 MHz | [Mini-Circuits ZFL-500LN+ datasheet (university lab copy)](https://www.eg.bucknell.edu/~dkelley/eceg497/lab/Datasheet_ZFL-500LNplus.pdf) | REV. E | Datasheet |

## Filters

| Part | Key figures | Source | Revision | Status |
|---|---|---|---|---|
| Nooelec Flamingo FM band-stop | -0.5 dB; 10 dB down 88 MHz-108 MHz | [Nooelec Flamingo FM datasheet](https://www.nooelec.com/datasheets/100780) | Revision 1, 2019-12-02 | Datasheet |
| Nooelec Flamingo+ FM band-stop | -0.25 dB; 60 dB down 88 MHz-108 MHz; 10 dB down 80 MHz-116 MHz | [Nooelec Flamingo+ FM product page](https://www.nooelec.com/store/flamingo-plus-fm.html) |  | Check |
| Nooelec Flamingo+ AM band-stop | -0.5 dB; 70 dB down 0.53 MHz-1.7 MHz | [Nooelec Flamingo+ AM product page](https://www.nooelec.com/store/flamingo-plus-am.html) |  | Check |
| RTL-SDR Blog broadcast FM band-stop | -0.5 dB; 50 dB down 88 MHz-108 MHz | [RTL-SDR Blog product page](https://www.rtl-sdr.com/product/rtl-sdr-blog-broadcast-fm-band-stop-filter/) |  | Check |
| RTL-SDR Blog broadcast AM block (high-pass) | -1 dB; 2.6 MHz-1.7 GHz; 60 dB down DC-1.7 MHz | [RTL-SDR Blog product announcement](https://www.rtl-sdr.com/?p=14900) | Posted 2017-02-08 | Check |
| Mini-Circuits ZX75LP-30+ low-pass (DC-30 MHz) | -1 dB; DC-30 MHz; 20 dB down 48 MHz-3 GHz | [Mini-Circuits ZX75LP-30+ datasheet](https://www.minicircuits.com/pdfs/ZX75LP-30+.pdf) | REV. A | Datasheet |
| Mini-Circuits SHP-50+ high-pass (41-800 MHz) | -0.5 dB; 41 MHz-800 MHz; 45 dB down DC-20 MHz; 20 dB down 20 MHz-26 MHz | [Mini-Circuits SHP-50+ datasheet](https://www.minicircuits.com/pdfs/SHP-50+.pdf) | Rev. D | Datasheet |
| Mini-Circuits SHP-200+ high-pass (185-3000 MHz) | -0.5 dB; 185 MHz-3 GHz; 40 dB down DC-90 MHz; 20 dB down 90 MHz-116 MHz | [Mini-Circuits SHP-200+ datasheet](https://www.minicircuits.com/pdfs/SHP-200+.pdf) | Rev. E, ECO-024585 | Datasheet |
| Mini-Circuits NLP-1000+ low-pass (DC-900 MHz) | -0.4 dB; DC-900 MHz; 20 dB down 1.34 GHz-1.75 GHz; 40 dB down 1.75 GHz-2 GHz | [Mini-Circuits NLP-1000+ datasheet](https://www.minicircuits.com/pdfs/NLP-1000+.pdf) | Rev. C | Datasheet |
| Mini-Circuits SBP-10.7+ band-pass (10.7 MHz) | -0.86 dB; 9.5 MHz-11.5 MHz; 35 dB down DC-0.6 MHz; 35 dB down 50 MHz-1 GHz | [Mini-Circuits SBP-10.7+ datasheet](https://www.minicircuits.com/pdfs/SBP-10.7+.pdf) | REV. C, ECO-024585 | Datasheet |
| FlightAware 1090 MHz band-pass filter | -1.65 dB; 98DC-1.15 GHz | [RTL-SDR Blog report of the launch](https://www.rtl-sdr.com/new-product-from-flightaware-a-1090-mhz-bandpass-filter-for-the-rtl-sdr/) | Posted 2015-09-05 | Check |

## Bias-Ts

| Part | Key figures | Source | Revision | Status |
|---|---|---|---|---|
| Mini-Circuits ZFBT-4R2GW+ bias-T (0.1-4200 MHz) | -0.6 dB; 0.1 MHz-4.2 GHz | [Mini-Circuits ZFBT-4R2GW+ datasheet](https://www.minicircuits.com/pdfs/ZFBT-4R2GW+.pdf) | REV. C, ECO-025025 | Datasheet |
| Mini-Circuits ZFBT-6G+ bias-T (10-6000 MHz) | -0.6 dB; 1DC-6 GHz | [Mini-Circuits ZFBT-6G+ datasheet](https://www.minicircuits.com/pdfs/ZFBT-6G+.pdf) | REV. D, ECO-025025 | Datasheet |

## Splitters

| Part | Key figures | Source | Revision | Status |
|---|---|---|---|---|
| Mini-Circuits ZFSC-2-1W+ 2-way splitter (1-750 MHz) | -3.51 dB; 1 MHz-750 MHz | [Mini-Circuits ZFSC-2-1W+ datasheet](https://www.minicircuits.com/pdfs/ZFSC-2-1W+.pdf) | REV. C | Datasheet |
| Mini-Circuits ZFSC-4-1+ 4-way splitter (1-1000 MHz) | -6.62 dB; 1 MHz-1 GHz | [Mini-Circuits ZFSC-4-1+ datasheet](https://www.minicircuits.com/pdfs/ZFSC-4-1+.pdf) | REV. D | Datasheet |
| Mini-Circuits ZAPD-21+ 2-way splitter (0.5-2 GHz) | -3.26 dB; 50DC-2 GHz | [Mini-Circuits ZAPD-21+ datasheet](https://www.minicircuits.com/pdfs/ZAPD-21+.pdf) | REV. E | Datasheet |

## Attenuators

| Part | Key figures | Source | Revision | Status |
|---|---|---|---|---|
| Mini-Circuits VAT-3+ 3 dB attenuator | -3 dB; DC-6 GHz | [Mini-Circuits VAT-series datasheet (K1-VAT kit)](https://www.mouser.com/datasheet/2/1030/K1_VAT_2b-1826374.pdf) | Rev. OR, date code 210416 | Datasheet |
| Mini-Circuits VAT-6+ 6 dB attenuator | -6 dB; DC-6 GHz | [Mini-Circuits VAT-series datasheet (K1-VAT kit)](https://www.mouser.com/datasheet/2/1030/K1_VAT_2b-1826374.pdf) | Rev. OR, date code 210416 | Datasheet |
| Mini-Circuits VAT-10+ 10 dB attenuator | -10 dB; DC-6 GHz | [Mini-Circuits VAT-series datasheet (K1-VAT kit)](https://www.mouser.com/datasheet/2/1030/K1_VAT_2b-1826374.pdf) | Rev. OR, date code 210416 | Datasheet |
| Mini-Circuits VAT-20+ 20 dB attenuator | -20 dB; DC-6 GHz | [Mini-Circuits VAT-series datasheet (K1-VAT kit)](https://www.mouser.com/datasheet/2/1030/K1_VAT_2b-1826374.pdf) | Rev. OR, date code 210416 | Datasheet |

## Not included yet

- Upconverters (Nooelec Ham It Up, SpyVerter): the chain model has no frequency shift yet, so a converter's gain would be applied at the wrong frequency.
- Measured S-parameter data: Mini-Circuits publishes Touchstone files for most of its parts; import them into your copy for better than datasheet accuracy.
