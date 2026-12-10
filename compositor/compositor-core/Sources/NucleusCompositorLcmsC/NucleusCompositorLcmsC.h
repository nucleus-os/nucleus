#ifndef NUCLEUS_COMPOSITOR_LCMS_C_H
#define NUCLEUS_COMPOSITOR_LCMS_C_H

/* Little CMS parses the ICC profiles that characterize outputs, through the
 * headers imported here. Its pixel-format constants are macros Swift cannot
 * import; the constants below name the formats the compositor and its
 * profile fixtures use. */

#include <lcms2.h>

static const cmsUInt32Number nucleus_lcms_rgb_double = TYPE_RGB_DBL;
static const cmsUInt32Number nucleus_lcms_rgb_float = TYPE_RGB_FLT;
static const cmsUInt32Number nucleus_lcms_xyz_double = TYPE_XYZ_DBL;
static const cmsUInt32Number nucleus_lcms_rgb_16 = TYPE_RGB_16;
static const cmsUInt32Number nucleus_lcms_lab_16 = TYPE_Lab_16;

#endif
