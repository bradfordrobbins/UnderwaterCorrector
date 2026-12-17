# Regression images

Drop reference photos here (jpg / png / heic). `scripts/regression_grid.sh` renders
each one through the editor pipeline at the default 40 ft, 15 ft and 80 ft settings
and writes `<name>_grid.png` per image plus `contact_sheet.png`.

Aim for one of each, so tuning is judged against the cases that disagree with each other:

| File (suggested)          | Scene                                                   |
|---------------------------|---------------------------------------------------------|
| `shallow_ambient.jpg`     | 3–8 m, sunlit, ambient light only                       |
| `deep_ambient.jpg`        | 20 m+, ambient only, heavy blue cast                    |
| `strobe_subject.jpg`      | Strobe-lit subject against blue water (already balanced)|
| `reef_no_subject.jpg`     | Reef / sand, nothing Vision should pick as a subject    |
| `diver_blue_water.jpg`    | Diver mid-water, clear silhouette for the mask          |
| `green_water.jpg`         | Freshwater / temperate green cast                       |

Images in this folder are bundled into the test target only, not the app.
