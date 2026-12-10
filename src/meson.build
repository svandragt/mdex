# Shared with tests/, which compiles Editor.vala, DocClaim.vala, Comments.vala, CommentsPane.vala, Coverage.vala, CoveragePane.vala, DiskChange.vala, Focus.vala, Herdr.vala, Preview.vala, Server.vala and MainWindow.vala on their own.
editor_source = files('Editor.vala')
claim_source = files('DocClaim.vala')
comments_source = files('Comments.vala')
commentspane_source = files('CommentsPane.vala')
coverage_source = files('Coverage.vala')
coveragepane_source = files('CoveragePane.vala')
diskchange_source = files('DiskChange.vala')
focus_source = files('Focus.vala')
herdr_source = files('Herdr.vala')
preview_source = files('Preview.vala')
server_source = files('Server.vala')
mainwindow_source = files('MainWindow.vala')

mdex_sources = files(
  'Application.vala',
  'MainWindow.vala',
  'Comments.vala',
  'CommentsPane.vala',
  'Coverage.vala',
  'CoveragePane.vala',
  'DiskChange.vala',
  'DocClaim.vala',
  'Editor.vala',
  'Focus.vala',
  'Herdr.vala',
  'Preview.vala',
  'Revisions.vala',
  'Server.vala',
)

executable(
  'mdex',
  mdex_sources,
  mdex_resources,
  dependencies: dependencies,
  install: true,
)
