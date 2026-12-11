from django.urls import path
from . import views
urlpatterns = [path('',views.home,name='home'),path('login/',views.login_view,name='login'),path('logout/',views.logout_view,name='logout'),path('list/<slug:name>/',views.page,name='page'),path('orders/<int:pk>/',views.order_detail,name='order_detail'),path('vehicles/<int:pk>/history/',views.vehicle_history,name='vehicle_history'),path('action/<slug:name>/',views.action,name='action')]
