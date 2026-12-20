; Name validation adds a spanning row immediately below its field.
(test "required-name"
  (steps
    (click (button "New Contact"))
    (expect-dump (window :width _ :height _
      (vstack :views 1
        (vstack :views 4 _
          (hstack :views 2 _
            (box :border line:1:separator :fill text-background
              (form :views 3 _
                (form-grid :columns (trailing fill) :rows 7 :height _
                  (form-row _ (text-field ""))
                  _ _ _ _ (form-row (labeled "Tags" :placement leading (token-field "Tags" :tokens ())))
                  (form-row (vstack :views 2 _ (text-area ""))))
                _)))
          _ _))))
    (fill (text-field "Name") "   ")
    (click (button "Save"))
    (expect-visible (text "Enter a name."))
    (expect-dump (window :width _ :height _
      (vstack :views 1
        (vstack :views 4 _
          (hstack :views 2 _
            (box :border line:1:separator :fill text-background
              (form :views 3 _
                (form-grid :columns (trailing fill) :rows 8 :height _
                  (form-row _ (text-field "   "))
                  (form-row (text "Enter a name." :color red :text-style caption1))
                  _ _ _ _ (form-row (labeled "Tags" :placement leading (token-field "Tags" :tokens ())))
                  (form-row (vstack :views 2 _ (text-area ""))))
                _)))
          _ _))))
    (expect-visible (text "200 of 200"))
    (fill (text-field "Name") "Mina Example")
    (click (button "Save"))
    (expect-absent (text "Enter a name."))
    (expect-visible (text "201 of 201"))))
