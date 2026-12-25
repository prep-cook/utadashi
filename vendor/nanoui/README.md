# nanoui in this repository

- Source: https://github.com/justrach/nanoui, version 0.16.2, commit `c34e7dd8aac741fd4bcf2c6527f3ecd4069a76b1`.
- Contents: only the paths that its `build.zig.zon` publishes, unchanged except for the patches below. Its licences are `LICENSE`, `THIRD_PARTY_NOTICES.md` and `third_party/licenses/`.
- `ime-no-field.patch` is already applied to `src/linux/ime.zig`. It gives the input method the focus only while a text field has it. Without it, fcitx5 opens its candidate window for keys that nothing takes, and the window loses those keys.
- `fonts-mapped.patch` is already applied to `src/ui/tt/fontmap.zig`. It maps font files on Linux and does not read them into memory: the two Noto Sans CJK faces took 38 MB. A font file that is shortened in place while the window is open would end the program, as it would through GTK, which maps the same files. Package managers put a new file in its place.
- `pictures-on-gpu.patch` is already applied to `src/linux/surface.zig` and `src/ui/opengl.zig`. Pictures go straight into the texture, as nanoui does with Metal, and no copy of its 16 MB stays in memory.
- `window-gpu-resources.patch` is already applied to `src/linux/surface.zig`. It deletes a window's textures, buffers and programs before GTK lets its OpenGL context go. The contexts of one display share these objects, so without it each closed window left about 23 MB in the GPU's memory until the program ended.

Our `build.zig` compiles `src/nanoui.zig` itself. The build file of nanoui would fetch its HTTP library, which we do not use, from the network.

This folder goes when upstream has the fixes: then depend on the release and delete the copy and the patches.
