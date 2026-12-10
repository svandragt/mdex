project('mdex', 'vala', 'c',
  version: '0.1.0',
)

gnome = import('gnome')
valac = meson.get_compiler('vala')

# GLib.dgettext includes gi18n-lib.h, which refuses to compile without a gettext package name.
add_project_arguments('-DGETTEXT_PACKAGE="mdex"', language: 'c')
# The C is valac output, so its warnings cannot be fixed in our Vala sources.
add_project_arguments('-w', language: 'c')

dependencies = [
  dependency('gtk4'),
  dependency('granite-7'),
  dependency('webkitgtk-6.0'),
  dependency('javascriptcoregtk-6.0'),
  dependency('gtksourceview-5'),
  dependency('json-glib-1.0'),
  dependency('libsoup-3.0'),
  dependency('gee-0.8'),
  valac.find_library('posix'),
]

subdir('data')
subdir('src')

subdir('tests')
