; Name validation adds a spanning row immediately below its field.
(test "required-name"
  (steps
    (await-work)
    (click (toolbar-item "New Contact"))
    (expect-tree (sheet "New Contact") (sheet "New Contact" :width _ :height _
        (vstack :views 1
          (form :views 3 _
            (form-grid :columns (trailing fill) :rows 7 :height _
              (form-row _ (text-field ""))
              _ _ _ _ (form-row (labeled "Tags" :placement leading (token-field "Tags" :tokens ())))
              (form-row (vstack :views 2 _ (text-area ""))))
            _))))
    (fill (text-field "Name") "   ")
    (click (button "Save"))
    (await-work)
    (expect-visible (text "Enter a name."))
    (expect-tree (sheet "New Contact") (sheet "New Contact" :width _ :height _
        (vstack :views 1
          (form :views 3 _
            (form-grid :columns (trailing fill) :rows 8 :height _
              (form-row _ (text-field "   "))
              (form-row (text "Enter a name." :color red :text-style caption1))
              _ _ _ _ (form-row (labeled "Tags" :placement leading (token-field "Tags" :tokens ())))
              (form-row (vstack :views 2 _ (text-area ""))))
            _))))
    (expect-visible (text "200 of 200"))
    (fill (text-field "Name") "Mina Example")
    (click (button "Save"))
    (await-work)
    (expect-absent (text "Enter a name."))
    (expect-visible (text "201 of 201"))))
