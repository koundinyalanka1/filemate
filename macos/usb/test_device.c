// Fake the USB descriptors and libmtp API at the device boundary. Compile
// against the release headers and the same bridge.c used in the app.
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <libusb.h>
#include <libmtp.h>

static int attached = 1;
static int opened;
static int handle;
static libusb_device *devices[] = {(libusb_device *)&handle, NULL};
static struct libusb_interface_descriptor alternate = {
  .bInterfaceClass = 6, .bInterfaceSubClass = 1, .bInterfaceProtocol = 1
};
static struct libusb_interface interface = {
  .altsetting = &alternate, .num_altsetting = 1
};
static struct libusb_config_descriptor config = {
  .bNumInterfaces = 1, .interface = &interface
};
static LIBMTP_devicestorage_t memory = {
  .id = 65537, .StorageDescription = "Internal storage", .MaxCapacity = 128000000000
};
static LIBMTP_mtpdevice_t phone = {.storage = &memory};

void unplug(void) { attached = 0; }
int sessions(void) { return opened; }

int libusb_init_context(libusb_context **ctx, const struct libusb_init_option *o, int n) {
  *ctx = (libusb_context *)&handle;
  return 0;
}
ssize_t libusb_get_device_list(libusb_context *ctx, libusb_device ***out) {
  *out = devices;
  return attached;
}
void libusb_free_device_list(libusb_device **list, int unref) {}
libusb_device *libusb_ref_device(libusb_device *d) { return d; }
void libusb_unref_device(libusb_device *d) {}
uint8_t libusb_get_bus_number(libusb_device *d) { return 3; }
uint8_t libusb_get_device_address(libusb_device *d) { return 7; }
int libusb_get_device_descriptor(libusb_device *dev, struct libusb_device_descriptor *d) {
  d->idVendor = 0x18d1;
  d->idProduct = 0x4ee1;
  return 0;
}
int libusb_get_active_config_descriptor(libusb_device *d, struct libusb_config_descriptor **out) {
  *out = &config;
  return 0;
}
int libusb_get_config_descriptor(libusb_device *d, uint8_t i, struct libusb_config_descriptor **out) {
  return -1;
}
void libusb_free_config_descriptor(struct libusb_config_descriptor *c) {}

void LIBMTP_Init(void) {}
int LIBMTP_Get_Supported_Devices_List(LIBMTP_device_entry_t **list, int *n) {
  *n = 0;
  return 0;
}
LIBMTP_error_number_t LIBMTP_Detect_Raw_Devices(LIBMTP_raw_device_t **list, int *n) {
  *list = calloc(1, sizeof(**list));
  (*list)->device_entry.vendor_id = 0x18d1;
  (*list)->device_entry.product_id = 0x4ee1;
  (*list)->bus_location = 3;
  (*list)->devnum = 7;
  *n = 1;
  return LIBMTP_ERROR_NONE;
}
LIBMTP_mtpdevice_t *LIBMTP_Open_Raw_Device_Uncached(LIBMTP_raw_device_t *d) {
  opened++;
  return &phone;
}
void LIBMTP_Release_Device(LIBMTP_mtpdevice_t *d) { opened--; }
LIBMTP_error_t *LIBMTP_Get_Errorstack(LIBMTP_mtpdevice_t *d) { return NULL; }
void LIBMTP_Clear_Errorstack(LIBMTP_mtpdevice_t *d) {}
LIBMTP_file_t *LIBMTP_Get_Files_And_Folders(LIBMTP_mtpdevice_t *d, uint32_t storage, uint32_t parent) {
  if (d != &phone || storage != memory.id) return NULL;
  LIBMTP_file_t *item = calloc(1, sizeof(*item));
  if (parent == LIBMTP_FILES_AND_FOLDERS_ROOT) {
    item->filetype = LIBMTP_FILETYPE_FOLDER;
    item->filename = "Documents";
    item->item_id = 777;
  } else if (parent == 777) {
    item->filetype = LIBMTP_FILETYPE_TEXT;
    item->filename = "café.txt";
    item->item_id = 888;
    item->filesize = 5;
  } else {
    free(item);
    return NULL;
  }
  return item;
}
void LIBMTP_destroy_file_t(LIBMTP_file_t *file) { free(file); }
int LIBMTP_Get_File_To_File(LIBMTP_mtpdevice_t *d, uint32_t id, const char *path,
                            LIBMTP_progressfunc_t progress, const void *data) {
  if (id != 888 || d != &phone) return -1;
  FILE *output = fopen(path, "wb");
  if (!output) return -1;
  fputs("hello", output);
  return fclose(output);
}

LIBMTP_file_t *LIBMTP_new_file_t(void) { return calloc(1, sizeof(LIBMTP_file_t)); }
int LIBMTP_Send_File_From_File(LIBMTP_mtpdevice_t *d, const char *path,
    LIBMTP_file_t *file, LIBMTP_progressfunc_t progress, const void *data) {
  if (d != &phone || file->parent_id != 777 || file->storage_id != memory.id ||
      file->filesize != 5 || !file->filename) return -1;
  file->item_id = 999;
  return 0;
}
uint32_t LIBMTP_Create_Folder(LIBMTP_mtpdevice_t *d, char *name, uint32_t parent, uint32_t storage) {
  return !parent && storage == memory.id ? 456 : 0;
}
int LIBMTP_Move_Object(LIBMTP_mtpdevice_t *d, uint32_t id, uint32_t storage, uint32_t parent) {
  return !(id == 999 && parent == 456 && storage == memory.id);
}
LIBMTP_file_t *LIBMTP_Get_Filemetadata(LIBMTP_mtpdevice_t *d, uint32_t id) {
  LIBMTP_file_t *item = LIBMTP_new_file_t();
  item->item_id = id;
  item->filename = id == 999 ? "copy.txt" : "Documents";
  item->storage_id = memory.id;
  item->filetype = id == 999 ? LIBMTP_FILETYPE_TEXT : LIBMTP_FILETYPE_FOLDER;
  return item;
}
int LIBMTP_Get_Children(LIBMTP_mtpdevice_t *d, uint32_t storage, uint32_t parent, uint32_t **out) {
  return parent == 777 ? 1 : 0;
}
int LIBMTP_Delete_Object(LIBMTP_mtpdevice_t *d, uint32_t id) {
  return id != 999;
}
