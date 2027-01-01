-- The clipboard's image, written to a new file: its path; nil when the clipboard holds no image; nil and true when saving it failed.
local dir = (vim.env.XDG_RUNTIME_DIR or "/tmp") .. "/hellion/images"
local function image_path(ext)
  vim.fn.mkdir(dir, "p")
  return ("%s/%d-%d.%s"):format(dir, os.time(), vim.uv.hrtime() % 1e6, ext)
end

local function wayland_image()
  local res = vim.system({ "wl-paste", "--list-types" }, { text = true }):wait()
  if res.code ~= 0 then return nil end
  local types = vim.split(res.stdout, "\n", { trimempty = true })
  local mime = vim.tbl_contains(types, "image/png") and "image/png" or nil
  for _, t in ipairs(types) do
    if not mime and t:match("^image/") then mime = t end
  end
  if not mime then return nil end
  local path = image_path(mime:match("^image/(%w+)") or "png")
  res = vim.system({ "sh", "-c", 'wl-paste --type "$1" > "$2"', "sh", mime, path }):wait()
  if res.code ~= 0 then return nil, true end
  return path
end

-- macOS, always as a PNG. A copied file counts only if it is an image itself
-- (Finder also puts the file's icon on the clipboard).
local MAC_IMAGE = [[
ObjC.import("AppKit");
function run(argv) {
const pb = $.NSPasteboard.generalPasteboard;
const url = pb.stringForType("public.file-url");
let data;
if (!url.isNil()) {
  const img = $.NSImage.alloc.initWithContentsOfURL($.NSURL.URLWithString(url));
  if (img.isNil()) return "none";
  data = img.TIFFRepresentation;
} else {
  const png = pb.dataForType("public.png");
  if (!png.isNil()) return png.writeToFileAtomically(argv[0], true) ? "ok" : "failed";
  data = pb.dataForType("public.tiff");
}
if (data.isNil()) return "none";
const rep = $.NSBitmapImageRep.imageRepWithData(data);
if (rep.isNil()) return "failed";
const out = rep.representationUsingTypeProperties($.NSBitmapImageFileTypePNG, $({}));
return !out.isNil() && out.writeToFileAtomically(argv[0], true) ? "ok" : "failed";
}]]
local function mac_image()
  local path = image_path("png")
  local res = vim.system({ "osascript", "-l", "JavaScript", "-e", MAC_IMAGE, path }, { text = true }):wait()
  local said = vim.trim(res.stdout or "")
  if res.code == 0 and said == "ok" then return path end
  return nil, res.code ~= 0 or said ~= "none"
end

return function()
  if vim.fn.executable("wl-paste") == 1 then return wayland_image() end
  if vim.fn.has("mac") == 1 then return mac_image() end
end
