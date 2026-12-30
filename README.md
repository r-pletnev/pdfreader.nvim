# pdfreader.nvim

Read and navigate PDF documents **without leaving Neovim**.  
pdfreader.nvim renders PDF pages directly in the terminal (via Kitty’s graphics
protocol).
![demo](https://github.com/user-attachments/assets/5a98c65f-650b-4548-b130-ee3118ac5e86)

---
## ✨ Features

* Render PDF pages in **standard**, **dark**, or **text-only** mode.
* Asynchronous image rendering with nearby-page prefetching and a bounded per-document cache.
* Automatic fit-to-window sizing, zoom controls, and a page information footer.
* Detect externally updated PDFs on redisplay or redraw, refreshing the page count and cache.
* **Bookmarks**
* **Telescope.nvim** integration.
* Works on Mac and Linux.

## 📋 Requirements

* [Kitty terminal](https://github.com/kovidgoyal/kitty) or [Ghostty](https://ghostty.org/)
* [Neovim](https://github.com/neovim/neovim) ≥ 0.11
* [ImageMagick](https://github.com/ImageMagick/ImageMagick)
* [Ghostscript](https://ghostscript.com/) (ImageMagick requires it for PDF support)
* [poppler-utils](https://poppler.freedesktop.org/)
* [Snacks.nvim](https://github.com/folke/snacks.nvim) with its image conversion and placement APIs (use an up-to-date version).
* [Telescope.nvim](https://github.com/nvim-telescope/telescope.nvim) for pickers.

If supported terminal is unavailable, the plugin will automatically work in *text* mode only.

## 📦 Installation

### lazy.nvim

```lua
{
  "r-pletnev/pdfreader.nvim",
  lazy   = false,
  dependencies = {
    "folke/snacks.nvim", -- image rendering
    "nvim-telescope/telescope.nvim", -- pickers

  },
  config = function()
    require("pdfreader").setup()
  end,
}
```

## 🚀 Usage

Open a PDF as you would any file:

```vim
:e ~/docs/paper.pdf
```

### Key mappings

| Key | Action            |
|-----|-------------------|
| `n` | Next page (accepts a count) |
| `p` | Previous page (accepts a count) |
| `G` | Prompt for a page number |
| `z` | Zoom **in**       |
| `q` | Zoom **out**      |
| `e` | Reset zoom to fit the window |

### `:PDFReader` sub-commands

| Command                                             | Description |
|-----------------------------------------------------|-------------|
| `:PDFReader setViewMode {standard, dark, text}`         | Change view mode |
| `:PDFReader setAutosave {on, off}`                     | Toggle autosave |
| `:PDFReader setPage {num}`                          | Jump to page |
| `:PDFReader addBookmark [{num}][,comment]`          | Add bookmark |
| `:PDFReader showBookmarks`                          | Telescope bookmarks picker |
| `:PDFReader showRecentBooks`                        | Telescope recent books picker |
| `:PDFReader saveState`                              | Force save state |
| `:PDFReader clearState`                             | Delete state & covers |
| `:PDFReader redrawPage`                             | Re-render current page |
| `:PDFReader showToc`                                | Show current book table of contents |

Command arguments are fully tab-completable.

Image pages render asynchronously. Previously rendered pages are reused, nearby pages
are prepared in the background, and the previous page stays visible while the next
page loads. Resizing a window updates the image placement without converting the PDF
again. The per-document PNG cache is limited to 96 pages or 512 MiB, excluding
protected pages when necessary, and is released when the last viewing buffer is deleted.

For externally generated PDFs (for example, Quarto output), call
`:PDFReader redrawPage` in the PDF buffer after the generator finishes. If the PDF
has changed, the old cache is invalidated and the current page is clamped to the new
page count. An explicit redraw also regenerates the current page of an unchanged PDF.

## 🛠 Troubleshooting

* **Blank buffer / no images** → ensure you are using supported terminal and have installed ImageMagick and poppler-utils.
* Consult `:messages` for detailed logs emitted by pdfreader.nvim.
* Run `:PDFCacheStats` to inspect active document caches, rendering jobs, and the current PDF buffer's requested and displayed page state. Image readiness and transmission flags describe Snacks' internal state, not terminal acknowledgements.

## 🤝 Contributing

Pull requests and issues are welcome!
