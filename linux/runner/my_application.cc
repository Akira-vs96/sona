#include "my_application.h"

#include <flutter_linux/flutter_linux.h>

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  FlMethodChannel* theme_channel;
  GtkCssProvider* css_provider;
  FlView* fl_view;
};

static const gchar* kDarkCss =
    "window, headerbar, .titlebar {"
    "  background-color: #141418;"
    "  background-image: none;"
    "  color: #F4F4F6;"
    "  border-color: #25252B;"
    "}";

static const gchar* kLightCss =
    "window, headerbar, .titlebar {"
    "  background-color: #F5F5F7;"
    "  background-image: none;"
    "  color: #141418;"
    "  border-color: #D9D9E0;"
    "}";

static void apply_window_theme(MyApplication* self, const gchar* mode) {
  GtkSettings* settings = gtk_settings_get_default();
  GdkScreen* screen = gdk_screen_get_default();
  bool is_light = strcmp(mode, "light") == 0;
  bool is_system = strcmp(mode, "system") == 0;

  if (settings != nullptr) {
    if (is_light) {
      g_object_set(settings, "gtk-application-prefer-dark-theme", FALSE, nullptr);
    } else if (is_system) {
      gtk_settings_reset_property(settings, "gtk-application-prefer-dark-theme");
    } else {
      g_object_set(settings, "gtk-application-prefer-dark-theme", TRUE, nullptr);
    }
  }

  if (self->css_provider != nullptr && screen != nullptr) {
    if (is_system) {
      gtk_style_context_remove_provider_for_screen(
          screen, GTK_STYLE_PROVIDER(self->css_provider));
    } else {
      gtk_css_provider_load_from_data(
          self->css_provider, is_light ? kLightCss : kDarkCss, -1, nullptr);
      gtk_style_context_add_provider_for_screen(
          screen, GTK_STYLE_PROVIDER(self->css_provider),
          GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
    }
  }

  if (self->fl_view != nullptr) {
    GdkRGBA bg;
    gdk_rgba_parse(&bg, is_light ? "#F5F5F7" : "#0F0F12");
    fl_view_set_background_color(self->fl_view, &bg);
  }
}

static void theme_method_call_cb(FlMethodChannel* channel,
                                 FlMethodCall* method_call,
                                 gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* method = fl_method_call_get_name(method_call);
  if (strcmp(method, "setThemeMode") == 0) {
    FlValue* args = fl_method_call_get_args(method_call);
    if (fl_value_get_type(args) == FL_VALUE_TYPE_STRING) {
      apply_window_theme(self, fl_value_get_string(args));
    }
    g_autoptr(FlMethodResponse) response =
        FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
    fl_method_call_respond(method_call, response, nullptr);
    return;
  }
  g_autoptr(FlMethodResponse) response =
      FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  fl_method_call_respond(method_call, response, nullptr);
}

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);

  GtkSettings* gtk_settings = gtk_settings_get_default();
  if (gtk_settings != nullptr) {
    g_object_set(gtk_settings, "gtk-application-prefer-dark-theme", TRUE, nullptr);
  }

  self->css_provider = gtk_css_provider_new();
  gtk_css_provider_load_from_data(self->css_provider, kDarkCss, -1, nullptr);
  gtk_style_context_add_provider_for_screen(
      gdk_screen_get_default(), GTK_STYLE_PROVIDER(self->css_provider),
      GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  gtk_window_set_default_size(window, 1280, 800);
  gtk_window_set_title(window, "Sona");

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  self->fl_view = view;
  GdkRGBA background_color;
  gdk_rgba_parse(&background_color, "#0F0F12");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->theme_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "dev.sona.player/window_theme",
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      self->theme_channel, theme_method_call_cb, self, nullptr);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_object(&self->theme_channel);
  g_clear_object(&self->css_provider);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_NON_UNIQUE, nullptr));
}
