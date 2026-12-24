// Экран с яркостью и клавиши Fn для ci/vm.sh: в QEMU таких устройств нет.
// Нажать клавишу: echo 225 > /sys/module/ams_test_backlight/parameters/press (225 ярче, 224 темнее, 247 режим «в самолёте»).
// Число ступеней яркости: параметр steps.
#include <linux/backlight.h>
#include <linux/input.h>
#include <linux/module.h>
#include <linux/platform_device.h>

static struct platform_device *parent;
static struct backlight_device *backlight;
static struct input_dev *keys;
static int steps = 937;
module_param(steps, int, 0444);

static int press(const char *value, const struct kernel_param *param)
{
	unsigned int code;
	int error = kstrtouint(value, 0, &code);

	if (error)
		return error;
	if (!keys || (code != KEY_BRIGHTNESSUP && code != KEY_BRIGHTNESSDOWN && code != KEY_RFKILL))
		return -EINVAL;
	input_report_key(keys, code, 1);
	input_sync(keys);
	input_report_key(keys, code, 0);
	input_sync(keys);
	return 0;
}

static const struct kernel_param_ops press_ops = {.set = press};
module_param_cb(press, &press_ops, NULL, 0200);

static int update(struct backlight_device *device) { return 0; }

static const struct backlight_ops ops = {.update_status = update};

static int __init start(void)
{
	const struct backlight_properties properties = {
		.type = BACKLIGHT_RAW, .max_brightness = steps, .brightness = steps,
	};
	int error;

	parent = platform_device_register_simple("ams_test_backlight", -1, NULL, 0);
	if (IS_ERR(parent))
		return PTR_ERR(parent);
	backlight = backlight_device_register("ams_test", &parent->dev, NULL, &ops, &properties);
	if (IS_ERR(backlight)) {
		error = PTR_ERR(backlight);
		goto unregister_parent;
	}
	keys = input_allocate_device();
	if (!keys) {
		error = -ENOMEM;
		goto unregister_backlight;
	}
	keys->name = "AMS test brightness keys";
	keys->id.bustype = BUS_HOST;
	input_set_capability(keys, EV_KEY, KEY_BRIGHTNESSUP);
	input_set_capability(keys, EV_KEY, KEY_BRIGHTNESSDOWN);
	input_set_capability(keys, EV_KEY, KEY_RFKILL);
	error = input_register_device(keys);
	if (!error)
		return 0;
	input_free_device(keys);
unregister_backlight:
	backlight_device_unregister(backlight);
unregister_parent:
	platform_device_unregister(parent);
	return error;
}

static void __exit stop(void)
{
	input_unregister_device(keys);
	backlight_device_unregister(backlight);
	platform_device_unregister(parent);
}

module_init(start);
module_exit(stop);
MODULE_DESCRIPTION("AMS test backlight and brightness keys");
MODULE_LICENSE("GPL");
