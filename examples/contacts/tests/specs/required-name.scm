; A Save without a name says so below the field, by VoiceOver too, and goes to the field.
(test "required-name"
  (steps
    (await-work)
    (click (toolbar-item "New Contact"))
    (expect-tree (sheet "New Contact") (sheet "New Contact" :width _ :height _
        (vstack :views 2 _
          (form :views 4 _ _
            (form-grid :columns (trailing fill) :rows 7 :height _
              (form-row _ (tooltip "" (text-field "")))
              _ _ _ _ (form-row (labeled "Tags" :placement leading (token-field "Tags" :tokens ())))
              (form-row (vstack :views 2 _ (text-area ""))))
            _))))
    (fill (text-field "Name") "   ")
    (fill (text-field "Email") "mina@example.com")
    (expect-announcements 0)
    (click (button "Save"))
    (await-work)
    (expect-visible (text "Enter a name."))
    (expect-focused (text-field "Name"))
    (expect-accessible (text-field "Name") :label "Name" :help "Enter a name.")
    (expect-announcement 1 "Enter a name.")
    (expect-tree (sheet "New Contact") (sheet "New Contact" :width _ :height _
        (vstack :views 2 _
          (form :views 4 _ _
            (form-grid :columns (trailing fill) :rows 8 :height _
              (form-row _ (tooltip "Enter a name." (text-field "   ")))
              (form-row (text "Enter a name." :color red :text-style caption1))
              _ _ _ _ (form-row (labeled "Tags" :placement leading (token-field "Tags" :tokens ())))
              (form-row (vstack :views 2 _ (text-area ""))))
            _))))
    (expect-visible (text "200 of 200"))
    (click (button "Save"))
    (expect-announcement 2 "Enter a name.")
    (fill (text-field "Email") "mina@example.org")
    (expect-visible (text "Enter a name."))
    (type (text-field "Name") "M")
    (expect-absent (text "Enter a name."))
    (expect-tree (sheet "New Contact") (sheet "New Contact" :width _ :height _
        (vstack :views 2 _
          (form :views 4 _ _
            (form-grid :columns (trailing fill) :rows 7 :height _
              (form-row _ (tooltip "" (text-field _)))
              _ _ _ _ _ _)
            _))))
    (fill (text-field "Name") "Mina Example")
    (click (button "Save"))
    (await-work)
    (expect-announcements 2)
    (expect-visible (text "201 of 201"))))
