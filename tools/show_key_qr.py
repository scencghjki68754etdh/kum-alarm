"""Show the OpenAI API key as a QR code on screen, so the Kum app can scan it.

The key is read from a .env file and kept in memory only: it is never printed,
logged or written to disk. The window closes by itself after two minutes, or on a click.

Usage: python tools/show_key_qr.py "C:\\path\\to\\.env"
"""
import os
import sys
import tkinter as tk

import qrcode
from PIL import ImageTk

CLOSE_AFTER_MS = int(os.environ.get("KUM_QR_SECONDS", "120")) * 1000


def read_key(path):
    with open(path, encoding="utf-8-sig") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            name, value = line.split("=", 1)
            if name.strip().upper() == "OPENAI_API_KEY":
                return value.strip().strip('"').strip("'")
    return None


def main():
    if len(sys.argv) < 2:
        print("usage: python tools/show_key_qr.py <path-to-.env>")
        return 2
    try:
        key = read_key(sys.argv[1])
    except OSError as e:
        print("cannot read the .env file:", type(e).__name__)
        return 1
    if not key or not key.startswith("sk-"):
        print("no OPENAI_API_KEY in that file")
        return 1

    qr = qrcode.QRCode(error_correction=qrcode.constants.ERROR_CORRECT_M, box_size=8, border=4)
    qr.add_data(key)
    qr.make(fit=True)
    made = qr.make_image(fill_color="black", back_color="white")
    image = made.get_image() if hasattr(made, "get_image") else made
    image = image.convert("RGB").resize((560, 560))
    del key

    root = tk.Tk()
    root.title("קום · סריקת מפתח · נסגר לבד בעוד 2 דקות")
    root.configure(bg="white")
    root.attributes("-topmost", True)
    photo = ImageTk.PhotoImage(image)
    label = tk.Label(root, image=photo, bg="white", cursor="hand2")
    label.pack(padx=24, pady=24)
    label.bind("<Button-1>", lambda _e: root.destroy())
    root.after(CLOSE_AFTER_MS, root.destroy)
    root.mainloop()
    print("QR window closed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
