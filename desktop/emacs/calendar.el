;;; calendar.el --- Desktop calendar backed by Org -*- lexical-binding: t; -*-

(require 'calfw-org)

(defvar my/calendar-event-file
  (expand-file-name "~/Dokumente/Notizen/Allgemein.org")
  "Org file for new appointments, under the Termine heading.")

(defvar-local my/calendar-selected-date nil
  "Last selected day, retained when clicking the toolbar.")

(defun my/calendar-remember-date ()
  "Remember a selected day without treating toolbar buttons as dates."
  (when-let* ((date (get-text-property (point) 'cfw:date)))
    (setq my/calendar-selected-date date)))

(setq calendar-week-start-day 1
      calfw-week-days-list '(1 2 3 4 5 6 0)
      calendar-day-name-array
      ["Sonntag" "Montag" "Dienstag" "Mittwoch" "Donnerstag" "Freitag" "Samstag"]
      calendar-month-name-array
      ["Januar" "Februar" "März" "April" "Mai" "Juni"
       "Juli" "August" "September" "Oktober" "November" "Dezember"]
      calfw-fchar-vertical-line ?│
      calfw-fchar-horizontal-line ?─
      calfw-fchar-junction ?┼
      calfw-fchar-top-left-corner ?┌
      calfw-fchar-top-right-corner ?┐
      calfw-fchar-left-junction ?├
      calfw-fchar-right-junction ?┤
      calfw-fchar-top-junction ?┬)

;; Use the active Emacs theme for colours, including light themes.
(custom-set-faces
 '(calfw-title-face ((t (:inherit font-lock-function-name-face :height 1.3 :weight bold))))
 '(calfw-header-face ((t (:inherit mode-line :weight bold))))
 '(calfw-grid-face ((t (:inherit shadow))))
 '(calfw-default-content-face ((t (:inherit default))))
 '(calfw-day-title-face ((t (:inherit default :weight bold))))
 '(calfw-default-day-face ((t (:inherit calfw-day-title-face))))
 '(calfw-saturday-face ((t (:inherit font-lock-comment-face :weight bold))))
 '(calfw-sunday-face ((t (:inherit font-lock-comment-face :weight bold))))
 '(calfw-today-title-face ((t (:inherit highlight :weight bold))))
 '(calfw-today-face ((t (:inherit hl-line))))
 '(calfw-toolbar-face ((t (:inherit default))))
 '(calfw-toolbar-button-on-face ((t (:inherit highlight :weight bold))))
 '(calfw-toolbar-button-off-face ((t (:inherit font-lock-keyword-face)))))

(defun my/calendar-refresh ()
  "Refresh an open month view after capturing an appointment."
  (when-let* ((buffer (get-buffer calfw-calendar-buffer-name)))
    (with-current-buffer buffer
      (when (calfw-cp-get-component)
        (calfw-refresh-calendar-buffer)))))

(defun my/calendar-new-event ()
  "Capture an editable appointment, defaulting to the selected day."
  (interactive)
  (let* ((date (or (get-text-property (point) 'cfw:date)
                   my/calendar-selected-date
                   (calendar-current-date)))
         (org-overriding-default-time (calfw-calendar-to-emacs date))
         (org-capture-templates
          `(("K" "Termin" entry
             (file+headline ,my/calendar-event-file "Termine")
             "* %^{Termin}\n%^{Datum und Uhrzeit}t\n%?\n"
             :empty-lines 1
             :after-finalize my/calendar-refresh))))
    (org-capture nil "K")))

(setq calfw-toolbar-buttons
      '((("Heute" . calfw-navi-goto-today-command)
         ("Neuer Termin" . my/calendar-new-event))
        . (("Tag" . (:view day))
           ("Woche" . (:view week))
           ("Monat" . (:view month)))))

(defvar my/calendar-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "c") #'my/calendar-new-event)
    (define-key map (kbd "SPC") #'calfw-org-open-agenda-day)
    map)
  "Extra commands in the month view; Org entries retain RET/click to edit.")

;;;###autoload
(defun my/calendar ()
  "Show appointments from `org-agenda-files' in a month grid.
Click an appointment or press RET on it to edit its Org source.
Use c or the Neuer Termin button to create an appointment."
  (interactive)
  (calfw-org-open-calendar nil "Termine"
                           (if (eq (frame-parameter nil 'background-mode) 'dark)
                               "#74bee9" "#4078a0")
                           :view 'month :custom-map my/calendar-map)
  (setq-local header-line-format
              "  c: Neuer Termin  ·  Klick/RET auf Termin: bearbeiten  ·  SPC: Tagesagenda  ·  g: aktualisieren")
  (setq-local line-spacing 0.1)
  (when (bound-and-true-p display-line-numbers-mode)
    (display-line-numbers-mode -1))
  ;; Recalculate the grid with the header line in place.
  (calfw-refresh-calendar-buffer)
  (my/calendar-remember-date)
  (add-hook 'post-command-hook #'my/calendar-remember-date nil t))

(provide 'my-calendar)
;;; calendar.el ends here
