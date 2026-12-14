extends "res://menus/components/menu_screen.gd"

func _ready() -> void:
	%SoundToggle.set_pressed_no_signal(AudioManager.play_sound)
	%MusicToggle.set_pressed_no_signal(AudioManager.play_music)
	%SfxToggle.set_pressed_no_signal(AudioManager.play_sfx)
	%SoundToggle.toggled.connect(AudioManager.adjust_sound_mute)
	%MusicToggle.toggled.connect(AudioManager.adjust_music_mute)
	%SfxToggle.toggled.connect(AudioManager.adjust_fx_mute)
	%RestorePurchasesButton.visible = PlatformServices.can_restore_purchases()
	if PlatformServices.is_ios():
		AppleStoreKit.restore_finished.connect(_on_restore_finished)

func _on_restore_purchases_pressed() -> void:
	%RestorePurchasesButton.disabled = true
	PlatformServices.restore_purchases()
	# Play has no completion callback; owned purchases simply re-arrive
	if not PlatformServices.is_ios():
		_on_restore_finished(true)

func _on_restore_finished(success: bool) -> void:
	%RestorePurchasesButton.disabled = false
	%RestorePurchasesButton.text = tr("Restore Purchases - Done") if success else tr("Restore Purchases - Try Again")

func _on_privacy_pressed() -> void:
	ScreenSwitcher.switch_screen_transition(ScreenSwitcher.SCREEN.PRIVACY)

func _on_credits_pressed() -> void:
	ScreenSwitcher.switch_screen_transition(ScreenSwitcher.SCREEN.CREDITS)
