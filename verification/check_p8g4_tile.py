"""P8-G4 bottom-right Tile, first and last conv1 output channel groups."""
from check_p8g2_tile import main

CASES = ((12, 12, 0), (12, 12, 248))


if __name__ == "__main__":
    main(cases=CASES, prefix="p8g4")
